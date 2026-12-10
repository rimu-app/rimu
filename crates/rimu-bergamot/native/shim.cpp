// C interface to the Bergamot translation engine, for the Rust side.
//
// Marian reports fatal problems by aborting the process; here it is told to
// throw instead, and every entry point turns an exception into an error
// string, so a broken model file cannot take the mail program down with it.

#include "shim.h"

#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "common/logging.h"
#include "translator/parser.h"
#include "translator/response.h"
#include "translator/response_options.h"
#include "translator/service.h"

using marian::bergamot::AsyncService;
using marian::bergamot::Response;
using marian::bergamot::ResponseOptions;
using marian::bergamot::TranslationModel;

struct RimuBergamotService {
  std::unique_ptr<AsyncService> service;
};

struct RimuBergamotModel {
  std::shared_ptr<TranslationModel> model;
};

namespace {

// Copies `text` into a malloc'd C string the caller frees.
char *copyString(const std::string &text) {
  char *out = static_cast<char *>(std::malloc(text.size() + 1));
  if (out != nullptr) {
    std::memcpy(out, text.c_str(), text.size() + 1);
  }
  return out;
}

// Stores `message` in `*error` when the caller asked for it.
void setError(char **error, const std::string &message) {
  if (error != nullptr) {
    *error = copyString(message);
  }
}

}  // namespace

extern "C" {

RimuBergamotService *rimu_bergamot_service_new(size_t workers, char **error) {
  try {
    marian::setThrowExceptionOnAbort(true);
    AsyncService::Config config;
    config.numWorkers = workers == 0 ? 1 : workers;
    config.cacheSize = 0;
    config.logger.level = "off";
    auto holder = std::make_unique<RimuBergamotService>();
    holder->service = std::make_unique<AsyncService>(config);
    return holder.release();
  } catch (const std::exception &e) {
    setError(error, e.what());
  } catch (...) {
    setError(error, "unknown error starting the translation service");
  }
  return nullptr;
}

void rimu_bergamot_service_free(RimuBergamotService *service) { delete service; }

RimuBergamotModel *rimu_bergamot_model_new(RimuBergamotService *service, const char *yaml, char **error) {
  if (service == nullptr || yaml == nullptr) {
    setError(error, "missing service or configuration");
    return nullptr;
  }
  try {
    auto options = marian::bergamot::parseOptionsFromString(std::string(yaml));
    auto holder = std::make_unique<RimuBergamotModel>();
    holder->model = service->service->createCompatibleModel(options);
    return holder.release();
  } catch (const std::exception &e) {
    setError(error, e.what());
  } catch (...) {
    setError(error, "unknown error loading the translation model");
  }
  return nullptr;
}

void rimu_bergamot_model_free(RimuBergamotModel *model) { delete model; }

int rimu_bergamot_translate(RimuBergamotService *service, RimuBergamotModel *first, RimuBergamotModel *pivot,
                            const char *const *inputs, size_t count, int html, char **outputs, char **error) {
  if (service == nullptr || first == nullptr || (count > 0 && (inputs == nullptr || outputs == nullptr))) {
    setError(error, "missing service, model or texts");
    return 1;
  }
  try {
    ResponseOptions options;
    options.HTML = html != 0;
    std::vector<std::string> results(count);
    std::mutex mutex;
    std::condition_variable done;
    size_t remaining = count;
    for (size_t i = 0; i < count; ++i) {
      auto callback = [&, i](Response &&response) {
        std::lock_guard<std::mutex> lock(mutex);
        results[i] = std::move(response.target.text);
        if (--remaining == 0) {
          done.notify_one();
        }
      };
      std::string source(inputs[i]);
      if (pivot != nullptr) {
        service->service->pivot(first->model, pivot->model, std::move(source), callback, options);
      } else {
        service->service->translate(first->model, std::move(source), callback, options);
      }
    }
    {
      std::unique_lock<std::mutex> lock(mutex);
      done.wait(lock, [&] { return remaining == 0; });
    }
    for (size_t i = 0; i < count; ++i) {
      outputs[i] = copyString(results[i]);
    }
    return 0;
  } catch (const std::exception &e) {
    setError(error, e.what());
  } catch (...) {
    setError(error, "unknown error while translating");
  }
  return 1;
}

void rimu_bergamot_string_free(char *string) { std::free(string); }

}  // extern "C"
