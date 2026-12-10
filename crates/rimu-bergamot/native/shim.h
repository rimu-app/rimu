/* C interface to the Bergamot translation engine, for the Rust side. */
#ifndef RIMU_BERGAMOT_SHIM_H
#define RIMU_BERGAMOT_SHIM_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A translation service: worker threads shared by every model. */
typedef struct RimuBergamotService RimuBergamotService;
/* One loaded model (one direction of one language pair). */
typedef struct RimuBergamotModel RimuBergamotModel;

/* Starts a service with `workers` translation threads (at least 1).
 * Returns NULL and sets `*error` (free with rimu_bergamot_string_free) on failure. */
RimuBergamotService *rimu_bergamot_service_new(size_t workers, char **error);

/* Stops the service's threads and frees it. Models must be freed first. NULL is ignored. */
void rimu_bergamot_service_free(RimuBergamotService *service);

/* Loads a model described by a Marian YAML configuration (absolute file paths).
 * Returns NULL and sets `*error` on failure. */
RimuBergamotModel *rimu_bergamot_model_new(RimuBergamotService *service, const char *yaml, char **error);

/* Frees a model. NULL is ignored. */
void rimu_bergamot_model_free(RimuBergamotModel *model);

/* Translates `count` UTF-8 texts through `first`, and then through `pivot` when it is not NULL.
 * With `html` not 0 the texts are HTML fragments and their tags are put back into the output.
 * On success returns 0 and fills `outputs[0..count]` with strings to free with
 * rimu_bergamot_string_free. On failure returns 1, sets `*error`, and leaves `outputs` empty. */
int rimu_bergamot_translate(RimuBergamotService *service, RimuBergamotModel *first, RimuBergamotModel *pivot,
                            const char *const *inputs, size_t count, int html, char **outputs, char **error);

/* Frees a string returned by this interface. NULL is ignored. */
void rimu_bergamot_string_free(char *string);

#ifdef __cplusplus
}
#endif

#endif
