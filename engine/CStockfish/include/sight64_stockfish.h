// sight64 — in-process bridge to the official Stockfish UCI loop.
//
// iOS does not allow an app to launch an external executable, so Stockfish is
// compiled into the app and its unmodified UCI loop runs on a dedicated thread.
// Commands go in through a blocking stream buffer that replaces std::cin, and
// every line the engine writes to std::cout is delivered to a callback.
//
// Stockfish is licensed under the GNU GPL v3. See engine/CStockfish/stockfish/Copying.txt.

#ifndef SIGHT64_STOCKFISH_H
#define SIGHT64_STOCKFISH_H

#ifdef __cplusplus
extern "C" {
#endif

/// Called once for every complete line the engine writes. `line` has no
/// trailing newline and is only valid for the duration of the call.
typedef void (*s64_line_callback)(void *_Nullable context, const char *_Nonnull line);

/// Starts the UCI loop on a background thread.
///
/// `network_directory` must contain the default NNUE file named by
/// `s64_default_network_name()`. Callers must verify the file exists before
/// starting: Stockfish terminates the process if its network cannot be loaded.
///
/// Returns 0 on success, 1 if the engine is already running, 2 if the
/// thread could not be created.
int s64_engine_start(const char *_Nonnull network_directory,
                     s64_line_callback _Nonnull callback,
                     void *_Nullable context);

/// Queues one UCI command (without a trailing newline). Thread-safe.
void s64_engine_send(const char *_Nonnull command);

/// Sends `quit`, closes the input stream and joins the engine thread.
void s64_engine_shutdown(void);

/// 1 while the UCI loop thread is alive.
int s64_engine_is_running(void);

/// The NNUE file name this build of Stockfish expects, e.g. "nn-1a298aa575a0.nnue".
const char *_Nonnull s64_default_network_name(void);

#ifdef __cplusplus
}
#endif

#endif
