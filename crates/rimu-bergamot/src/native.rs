//! The compiled engine behind [`crate::Engine`]: calls into `native/shim.cpp`.

use std::collections::HashMap;
use std::ffi::{c_char, c_int, CStr, CString};
use std::ptr;
use std::sync::Mutex;

use crate::{EngineError, Markup, ModelFiles};

/// Opaque service handle of the C interface.
#[repr(C)]
struct RawService {
    _private: [u8; 0],
}

/// Opaque model handle of the C interface.
#[repr(C)]
struct RawModel {
    _private: [u8; 0],
}

extern "C" {
    fn rimu_bergamot_service_new(workers: usize, error: *mut *mut c_char) -> *mut RawService;
    fn rimu_bergamot_service_free(service: *mut RawService);
    fn rimu_bergamot_model_new(service: *mut RawService, yaml: *const c_char, error: *mut *mut c_char)
        -> *mut RawModel;
    fn rimu_bergamot_model_free(model: *mut RawModel);
    fn rimu_bergamot_translate(
        service: *mut RawService,
        first: *mut RawModel,
        pivot: *mut RawModel,
        inputs: *const *const c_char,
        count: usize,
        html: c_int,
        outputs: *mut *mut c_char,
        error: *mut *mut c_char,
    ) -> c_int;
    fn rimu_bergamot_string_free(string: *mut c_char);
}

/// The most models kept loaded; one more empties the set first.
const MAX_LOADED_MODELS: usize = 4;

/// Takes ownership of a string the C interface returned.
///
/// Input: the pointer, possibly null. Returns its text (empty for null) and
/// frees it.
fn take_string(pointer: *mut c_char) -> String {
    if pointer.is_null() {
        return String::new();
    }
    // SAFETY: the C interface returns NUL-terminated strings it allocated,
    // and each is taken exactly once.
    let text = unsafe { CStr::from_ptr(pointer) }.to_string_lossy().into_owned();
    // SAFETY: the pointer came from the C interface and is not used again.
    unsafe { rimu_bergamot_string_free(pointer) };
    text
}

/// The loaded models, by the files they were loaded from.
struct Models(HashMap<ModelFiles, *mut RawModel>);

impl Models {
    /// Frees every loaded model.
    fn clear(&mut self) {
        for (_, model) in self.0.drain() {
            // SAFETY: each pointer came from `rimu_bergamot_model_new` and
            // leaves the map here, so it is freed once.
            unsafe { rimu_bergamot_model_free(model) };
        }
    }
}

/// The service and its models.
pub(crate) struct Native {
    /// The C++ service; freed in `Drop`, after the models.
    service: *mut RawService,
    /// Loaded models. The lock is held for a whole translation, so a model
    /// is never freed while it is in use.
    models: Mutex<Models>,
}

// SAFETY: the service is only reached through `&self` methods that hold the
// `models` lock for the whole call, so calls never overlap.
unsafe impl Send for Native {}
// SAFETY: as above; shared references serialise on the lock.
unsafe impl Sync for Native {}

impl Native {
    /// Starts the service with `workers` threads.
    pub(crate) fn new(workers: usize) -> Result<Self, EngineError> {
        let mut error = ptr::null_mut();
        // SAFETY: `error` is a valid place for the interface to store a string.
        let service = unsafe { rimu_bergamot_service_new(workers.max(1), &mut error) };
        if service.is_null() {
            return Err(EngineError::Start(take_string(error)));
        }
        Ok(Self { service, models: Mutex::new(Models(HashMap::new())) })
    }

    /// The loaded model for `files`, loading it first when needed.
    fn model(&self, models: &mut Models, files: &ModelFiles) -> Result<*mut RawModel, EngineError> {
        if let Some(model) = models.0.get(files) {
            return Ok(*model);
        }
        if models.0.len() >= MAX_LOADED_MODELS {
            models.clear();
        }
        let yaml = CString::new(files.config()).map_err(|_| EngineError::ZeroByte)?;
        let mut error = ptr::null_mut();
        // SAFETY: the service is alive, `yaml` is NUL-terminated and `error`
        // is a valid place for a string.
        let model = unsafe { rimu_bergamot_model_new(self.service, yaml.as_ptr(), &mut error) };
        if model.is_null() {
            return Err(EngineError::Model(take_string(error)));
        }
        models.0.insert(files.clone(), model);
        Ok(model)
    }

    /// See [`crate::Engine::translate`].
    pub(crate) fn translate(
        &self,
        chain: &[ModelFiles],
        texts: &[&str],
        markup: Markup,
    ) -> Result<Vec<String>, EngineError> {
        let (first, pivot) = match chain {
            [first] => (first, None),
            [first, pivot] => (first, Some(pivot)),
            _ => return Err(EngineError::Translate("a translation takes one or two models".to_string())),
        };
        if texts.is_empty() {
            return Ok(Vec::new());
        }
        let inputs: Vec<CString> = texts
            .iter()
            .map(|text| CString::new(*text).map_err(|_| EngineError::ZeroByte))
            .collect::<Result<_, _>>()?;
        let input_pointers: Vec<*const c_char> = inputs.iter().map(|text| text.as_ptr()).collect();
        let mut models = self.models.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        // Load the second model first: loading may empty the set, and the
        // first model's pointer must still be valid afterwards.
        let wanted = usize::from(pivot.is_some()) + 1;
        if models.0.len() + wanted > MAX_LOADED_MODELS
            && !(models.0.contains_key(first) && pivot.is_none_or(|p| models.0.contains_key(p)))
        {
            models.clear();
        }
        let first = self.model(&mut models, first)?;
        let pivot = match pivot {
            Some(files) => self.model(&mut models, files)?,
            None => ptr::null_mut(),
        };
        let mut outputs: Vec<*mut c_char> = vec![ptr::null_mut(); texts.len()];
        let mut error = ptr::null_mut();
        let html = c_int::from(matches!(markup, Markup::Html));
        // SAFETY: the service and both models are alive and guarded by the
        // lock; `input_pointers` holds `texts.len()` NUL-terminated strings
        // that outlive the call; `outputs` has room for as many pointers.
        let status = unsafe {
            rimu_bergamot_translate(
                self.service,
                first,
                pivot,
                input_pointers.as_ptr(),
                texts.len(),
                html,
                outputs.as_mut_ptr(),
                &mut error,
            )
        };
        if status != 0 {
            return Err(EngineError::Translate(take_string(error)));
        }
        Ok(outputs.into_iter().map(take_string).collect())
    }
}

impl Drop for Native {
    fn drop(&mut self) {
        self.models.lock().unwrap_or_else(std::sync::PoisonError::into_inner).clear();
        // SAFETY: the service came from `rimu_bergamot_service_new`, its
        // models are freed, and it is not used after this.
        unsafe { rimu_bergamot_service_free(self.service) };
    }
}
