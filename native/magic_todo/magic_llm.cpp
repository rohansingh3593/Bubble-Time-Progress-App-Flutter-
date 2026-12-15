#include "llama.h"

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#if defined(_WIN32)
#define MAGIC_EXPORT extern "C" __declspec(dllexport)
#else
#define MAGIC_EXPORT extern "C" __attribute__((visibility("default")))
#endif

namespace {
constexpr int kContext = 3072;
constexpr int kMaxOutputTokens = 768;
constexpr int kCancelled = -2;
constexpr int kModelError = -3;
constexpr int kTooLong = -4;
constexpr int kGenerationError = -5;
std::atomic<int64_t> cancelled_request{0};
std::mutex generation_mutex;

bool cancelled(void* data) {
    return cancelled_request.load() == *static_cast<int64_t*>(data);
}

bool keep_loading(float, void* data) {
    return !cancelled(data);
}

void ignore_logs(ggml_log_level, const char*, void*) {}

}  // namespace

MAGIC_EXPORT void momentum_magic_cancel(int64_t request) {
    cancelled_request.store(request);
}

MAGIC_EXPORT int32_t momentum_magic_generate_v2(
    const char* path, const char* prompt, const char* rules,
    int64_t request, char* output, int32_t capacity) {
    std::lock_guard<std::mutex> lock(generation_mutex);
    try {
        if (cancelled(&request)) return kCancelled;
        static const bool initialized = [] {
            llama_log_set(ignore_logs, nullptr);
            llama_backend_init();
            return true;
        }();
        (void) initialized;

        auto model_params = llama_model_default_params();
        model_params.n_gpu_layers = 0;
        model_params.progress_callback = keep_loading;
        model_params.progress_callback_user_data = &request;
        std::unique_ptr<llama_model, decltype(&llama_model_free)> model(
            llama_model_load_from_file(path, model_params), llama_model_free);
        if (cancelled(&request)) return kCancelled;
        if (!model) return kModelError;
        const llama_vocab* vocab = llama_model_get_vocab(model.get());

        std::vector<llama_token> tokens(kContext - kMaxOutputTokens);
        const int count = llama_tokenize(vocab, prompt, static_cast<int>(std::strlen(prompt)),
                                         tokens.data(), static_cast<int>(tokens.size()), true, true);
        if (count <= 0) return kTooLong;

        auto params = llama_context_default_params();
        params.n_ctx = kContext;
        params.n_batch = 256;
        params.n_threads = static_cast<int>(std::clamp(std::thread::hardware_concurrency(), 2u, 4u));
        params.n_threads_batch = params.n_threads;
        params.abort_callback = cancelled;
        params.abort_callback_data = &request;
        std::unique_ptr<llama_context, decltype(&llama_free)> context(
            llama_init_from_model(model.get(), params), llama_free);
        if (!context) return kModelError;

        auto sampler_params = llama_sampler_chain_default_params();
        std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
            llama_sampler_chain_init(sampler_params), llama_sampler_free);
        auto* grammar = llama_sampler_init_grammar(vocab, rules, "root");
        if (!sampler || !grammar) {
            if (grammar) llama_sampler_free(grammar);
            return kGenerationError;
        }
        llama_sampler_chain_add(sampler.get(), grammar);
        llama_sampler_chain_add(sampler.get(), llama_sampler_init_greedy());

        for (int offset = 0; offset < count; offset += 256) {
            auto batch = llama_batch_get_one(tokens.data() + offset, std::min(256, count - offset));
            if (llama_decode(context.get(), batch) != 0) {
                return cancelled(&request) ? kCancelled : kGenerationError;
            }
        }
        std::string result;
        for (int i = 0; i < kMaxOutputTokens; ++i) {
            if (cancelled(&request)) return kCancelled;
            auto token = llama_sampler_sample(sampler.get(), context.get(), -1);
            if (llama_vocab_is_eog(vocab, token)) break;
            char piece[1024];
            const int size = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
            if (size < 0 || result.size() + size >= static_cast<size_t>(capacity)) {
                return kGenerationError;
            }
            result.append(piece, size);
            auto batch = llama_batch_get_one(&token, 1);
            if (llama_decode(context.get(), batch) != 0) {
                return cancelled(&request) ? kCancelled : kGenerationError;
            }
        }
        std::memcpy(output, result.data(), result.size());
        return static_cast<int32_t>(result.size());
    } catch (...) {
        return kGenerationError;
    }
}
