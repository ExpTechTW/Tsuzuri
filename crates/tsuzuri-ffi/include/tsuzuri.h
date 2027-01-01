/* C ABI of the Tsuzuri engine (crates/tsuzuri-ffi). Strings are NUL-terminated UTF-8: a context with U+0000
 * in it ends there, so callers drop NULs from the text they pass.
 *
 * One engine holds the mapped model, one conversion state and the beam search buffers; calls on one engine are
 * serialised inside. After tsz_close the engine pointer is invalid: no call may use it again.
 * Key strings use the model's key tokens: Dachen keys and ASCII as typed ("rup wu0"), "<S>" before the base
 * key of a shifted key, full-width punctuation as "<，>". Keys the model does not know are ignored.
 *
 * Clauses: the engine cuts the keys after full-width clause punctuation (，、；：。！？ and closing brackets or
 * more punctuation right after it; "<S>1", "<S>/", "<S>;" followed by a space in English) and converts clause
 * by clause, each with the text before it as context. Punctuation keys alone ("<！><？>") come out as typed.
 * White space at the end of `context` is ignored. One clause writes at most tsz_max_out characters: see
 * tsz_hint. */
#ifndef TSUZURI_H
#define TSUZURI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TszEngine TszEngine;

/* Maps the model file; NULL if it cannot be read (the reason goes to stderr). */
TszEngine *tsz_open(const char *model_path);

void tsz_close(TszEngine *engine);

/* Bytes that always hold a conversion (longer output is cut at a character boundary) and its NUL. */
#define TSZ_OUT_BYTES 1025

/* Converts `keys` given the text left of the cursor (`context`, may be ""). Writes the result into `out`
 * (at most `cap` bytes including the NUL, cut at a character boundary) and returns its length in bytes
 * without the NUL, or -1 for bad arguments. TSZ_OUT_BYTES always suffice. */
int32_t tsz_convert(TszEngine *engine, const char *context, const char *keys, char *out, size_t cap);

/* Like tsz_convert, with the output starting with `fixed` (text the user already chose): the model continues
 * after it. `fixed` is split over the clauses at their punctuation; inside the last one at most tsz_max_fixed
 * characters count (longer text is cut). */
int32_t tsz_convert_fixed(TszEngine *engine, const char *context, const char *keys, const char *fixed, char *out,
                          size_t cap);

/* Like tsz_convert_fixed, with a whole choice at the start of `fixed`: its first `choice_bytes` bytes were
 * chosen for the first `choice_keys` bytes of `keys` (a whole output or the keys as typed picked from the list).
 * Those keys are written as chosen and the keys after them are converted as new clauses after it; the rest of
 * `fixed` starts their output. A choice that does not end at a key boundary is ignored; 0, 0 is none. A front
 * end passes what a chosen candidate covered, so that the choice survives later keys. */
int32_t tsz_convert_at(TszEngine *engine, const char *context, const char *keys, const char *fixed,
                       uint32_t choice_keys, uint32_t choice_bytes, char *out, size_t cap);

/* What to do after the last conversion on this engine (candidate calls do not change it). */
#define TSZ_HINT_NONE 0
/* The open clause is within 5 characters of tsz_max_out and the keys end at a boundary (a tone key or space,
 * punctuation, a finished kana): commit the shown text before the next typing key, which starts a new
 * composition. */
#define TSZ_HINT_COMMIT_BEFORE_NEXT 1
/* The open clause filled tsz_max_out characters and was cut: take the last key press back, convert and commit
 * the rest, and type that press again into a new composition. */
#define TSZ_HINT_OVERFLOW 2
/* One of TSZ_HINT_*; -1 for NULL. */
int32_t tsz_hint(const TszEngine *engine);

/* Most characters one clause writes (the model's max_out). */
uint32_t tsz_max_out(const TszEngine *engine);

/* Candidate kinds for tsz_candidates. */
#define TSZ_MODE_SENTENCE 0  /* whole outputs after `fixed`, best first (beam search) */
#define TSZ_MODE_NEXT_CHAR 1 /* the likeliest next characters after `fixed`, each completed greedily */
/* A buffer this large holds every candidate list. */
#define TSZ_CANDIDATES_BYTES 10240

/* Lists up to `n` candidates (at most tsz_max_candidates) for `keys` after `context`; every candidate is a whole
 * output starting with `fixed` ("" for none). Sentence candidates change the last converted clause (the
 * earlier ones stay as converted), next-character candidates the clause where `fixed` ends. Near-duplicates
 * (trailing punctuation, ー or space the keys do not end with), candidates with leaked raw keys and
 * simplified-only characters are left out. `out` receives the candidates, each followed by a NUL, and one more
 * NUL at the end ("a\0b\0\0"); only whole candidates are written. Returns how many were written, or -1 for
 * bad arguments (including an unknown mode). */
int32_t tsz_candidates(TszEngine *engine, const char *context, const char *keys, const char *fixed, uint32_t mode,
                       uint32_t n, char *out, size_t cap);

/* tsz_candidates with a whole choice as in tsz_convert_at. */
int32_t tsz_candidates_at(TszEngine *engine, const char *context, const char *keys, const char *fixed,
                          uint32_t choice_keys, uint32_t choice_bytes, uint32_t mode, uint32_t n, char *out,
                          size_t cap);

/* Most candidates one tsz_candidates call returns. */
uint32_t tsz_max_candidates(void);

/* Longest fixed output in characters. */
uint32_t tsz_max_fixed(const TszEngine *engine);

/* Forgets the cached row. */
void tsz_reset(TszEngine *engine);

/* Longest key sequence one clause takes (later keys are ignored: commit before). */
uint32_t tsz_max_keys(const TszEngine *engine);

/* Number of key tokens in `keys`. */
uint32_t tsz_key_count(const char *keys);

/* Backspace by unit: the byte offset in `keys` where the last unit begins, so that keeping keys[0..offset)
 * takes back what the output's last character took. The unit is read from the last character of `output`
 * (what the keys show now, may be "" or NULL): a Han character typed in zhuyin is one Dachen syllable (the
 * tone key and the longest run of up to three keys before it that spells a syllable; an unfinished syllable the
 * same way), a Han character typed in romaji its reading (one kana, two after a long vowel or ん), a kana one
 * romaji kana ("ka", "shi", "kwa", "xtsu", "nn"), anything else one key press. A shifted key ("<S>a") or bracketed key ("<，>") is one press. Always at a press
 * boundary; 0 for NULL or empty keys. Does not need an engine. */
uint32_t tsz_unit_start(const char *keys, const char *output);

#ifdef __cplusplus
}
#endif

#endif
