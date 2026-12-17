#include <algorithm>
#include <chrono>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <thread>

#include "llama.h"

extern "C" int32_t momentum_magic_generate_v2(const char*, const char*, const char*,
                                              int64_t, char*, int32_t);

using Clock = std::chrono::steady_clock;

std::string read_file(const char* path) {
    std::ifstream file(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}

void emit(const char* metric, Clock::time_point start) {
    const auto us = std::chrono::duration_cast<std::chrono::microseconds>(
        Clock::now() - start).count();
    std::cout << "MAGIC_PERF {\"count\":0,\"metric\":\"" << metric
              << "\",\"values\":[" << us << "]}\n";
}

int main(int argc, char** argv) {
    if (argc == 3 && std::string(argv[1]) == "init") {
        const auto start = Clock::now();
        llama_log_set([](ggml_log_level, const char*, void*) {}, nullptr);
        llama_backend_init();
        auto model_params = llama_model_default_params();
        model_params.n_gpu_layers = 0;
        auto* model = llama_model_load_from_file(argv[2], model_params);
        if (!model) return 2;

        auto context_params = llama_context_default_params();
        context_params.n_ctx = 3072;
        context_params.n_batch = 256;
        context_params.n_threads = std::clamp(std::thread::hardware_concurrency(), 2u, 4u);
        context_params.n_threads_batch = context_params.n_threads;
        auto* context = llama_init_from_model(model, context_params);
        if (context) emit("android_ai_init", start);
        llama_free(context);
        llama_model_free(model);
        return context ? 0 : 3;
    }
    if (argc == 5 && std::string(argv[1]) == "generate") {
        const auto prompt = read_file(argv[3]);
        const auto grammar = read_file(argv[4]);
        if (prompt.empty() || grammar.empty()) return 4;
        char output[32768];
        const auto start = Clock::now();
        const auto size = momentum_magic_generate_v2(
            argv[2], prompt.c_str(), grammar.c_str(), 1, output, sizeof(output));
        if (size <= 0) {
            std::cerr << "Generation status " << size << '\n';
            return 5;
        }
        emit("android_ai_generate", start);
        std::cout.write(output, size) << '\n';
        return 0;
    }
    std::cerr << "Usage: android_model init MODEL | generate MODEL PROMPT GRAMMAR\n";
    return 1;
}
