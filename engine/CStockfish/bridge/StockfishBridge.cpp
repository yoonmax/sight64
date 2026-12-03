// sight64 — in-process bridge to the official Stockfish UCI loop.
// Stockfish is licensed under the GNU GPL v3. See ../stockfish/Copying.txt.

#include "sight64_stockfish.h"

#include <pthread.h>

#include <condition_variable>
#include <deque>
#include <iostream>
#include <memory>
#include <mutex>
#include <streambuf>
#include <string>

#include "attacks.h"
#include "evaluate.h"
#include "misc.h"
#include "position.h"
#include "tune.h"
#include "uci.h"

namespace {

/// Input side: a blocking stream buffer that std::cin reads from.
class BlockingInputBuffer final: public std::streambuf {
   public:
    void push(const std::string& line) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (closed_)
                return;
            pending_.insert(pending_.end(), line.begin(), line.end());
            pending_.push_back('\n');
        }
        ready_.notify_one();
    }

    void close() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            closed_ = true;
        }
        ready_.notify_all();
    }

    void reset() {
        std::lock_guard<std::mutex> lock(mutex_);
        pending_.clear();
        closed_ = false;
        setg(nullptr, nullptr, nullptr);
    }

   protected:
    int_type underflow() override {
        std::unique_lock<std::mutex> lock(mutex_);
        ready_.wait(lock, [this] { return !pending_.empty() || closed_; });
        if (pending_.empty())
            return traits_type::eof();
        current_ = pending_.front();
        pending_.pop_front();
        setg(&current_, &current_, &current_ + 1);
        return traits_type::to_int_type(current_);
    }

   private:
    std::mutex              mutex_;
    std::condition_variable ready_;
    std::deque<char>        pending_;
    bool                    closed_ = false;
    char                    current_ = 0;
};

/// Output side: splits everything written to std::cout into lines.
class LineOutputBuffer final: public std::streambuf {
   public:
    void configure(s64_line_callback callback, void* context) {
        std::lock_guard<std::mutex> lock(mutex_);
        callback_ = callback;
        context_  = context;
        line_.clear();
    }

   protected:
    int_type overflow(int_type ch) override {
        if (traits_type::eq_int_type(ch, traits_type::eof()))
            return traits_type::not_eof(ch);
        std::lock_guard<std::mutex> lock(mutex_);
        const char c = traits_type::to_char_type(ch);
        if (c == '\n')
            emit_locked();
        else if (c != '\r')
            line_.push_back(c);
        return ch;
    }

    std::streamsize xsputn(const char* s, std::streamsize n) override {
        for (std::streamsize i = 0; i < n; ++i)
            overflow(traits_type::to_int_type(s[i]));
        return n;
    }

    int sync() override { return 0; }

   private:
    void emit_locked() {
        if (callback_)
            callback_(context_, line_.c_str());
        line_.clear();
    }

    std::mutex        mutex_;
    std::string       line_;
    s64_line_callback callback_ = nullptr;
    void*             context_  = nullptr;
};

BlockingInputBuffer g_input;
LineOutputBuffer    g_output;
std::mutex          g_lifecycle;
pthread_t           g_thread;
bool                g_running = false;
std::string         g_argv0;
std::once_flag      g_static_init;

void* engine_thread_main(void*) {
    std::streambuf* const original_in  = std::cin.rdbuf(&g_input);
    std::streambuf* const original_out = std::cout.rdbuf(&g_output);

    std::call_once(g_static_init, [] {
        Stockfish::Attacks::init();
        Stockfish::Position::init();
    });

    {
        // argv[0] points into the network directory so Stockfish resolves the
        // default NNUE file relative to it, exactly as it would next to a binary.
        char* argv[] = {g_argv0.data(), nullptr};
        auto  cli    = Stockfish::CommandLine(1, argv);
        auto  uci    = std::make_unique<Stockfish::UCIEngine>(std::move(cli));
        Stockfish::Tune::init(uci->engine_options());
        uci->loop();
    }

    std::cin.rdbuf(original_in);
    std::cout.rdbuf(original_out);

    std::lock_guard<std::mutex> lock(g_lifecycle);
    g_running = false;
    return nullptr;
}

}  // namespace

extern "C" int s64_engine_start(const char* network_directory,
                                s64_line_callback callback,
                                void* context) {
    std::lock_guard<std::mutex> lock(g_lifecycle);
    if (g_running)
        return 1;

    std::string directory(network_directory);
    if (!directory.empty() && directory.back() != '/')
        directory.push_back('/');
    g_argv0 = directory + "stockfish";

    g_input.reset();
    g_output.configure(callback, context);

    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    // Matches the stack size Stockfish requests for its own search threads.
    pthread_attr_setstacksize(&attributes, 8 * 1024 * 1024);
    const int status = pthread_create(&g_thread, &attributes, engine_thread_main, nullptr);
    pthread_attr_destroy(&attributes);
    if (status != 0)
        return 2;

    g_running = true;
    return 0;
}

extern "C" void s64_engine_send(const char* command) { g_input.push(std::string(command)); }

extern "C" void s64_engine_shutdown(void) {
    pthread_t thread;
    {
        std::lock_guard<std::mutex> lock(g_lifecycle);
        if (!g_running)
            return;
        thread = g_thread;
    }
    g_input.push("stop");
    g_input.push("quit");
    g_input.close();
    pthread_join(thread, nullptr);
    g_output.configure(nullptr, nullptr);
}

extern "C" int s64_engine_is_running(void) {
    std::lock_guard<std::mutex> lock(g_lifecycle);
    return g_running ? 1 : 0;
}

extern "C" const char* s64_default_network_name(void) { return EvalFileDefaultName; }
