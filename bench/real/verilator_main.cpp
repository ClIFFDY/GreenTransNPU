#include "Vsoc_vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <cstdlib>

double sc_time_stamp() { return 0.0; }

int main(int argc, char** argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    std::printf("main start\n");
    uint32_t trace_start = 0;
    uint32_t trace_end = 0;
    uint32_t trace_events = 0;
    for (int i = 1; i < argc; i++) {
        if (std::strncmp(argv[i], "+trace_start=", 13) == 0 ||
            std::strncmp(argv[i], "--trace-start=", 14) == 0) {
            const char* p = std::strchr(argv[i], '=');
            if (p) trace_start = (uint32_t)std::strtoul(p + 1, nullptr, 0);
        }
        else if (std::strncmp(argv[i], "+trace_end=", 11) == 0 ||
                 std::strncmp(argv[i], "--trace-end=", 12) == 0) {
            const char* p = std::strchr(argv[i], '=');
            if (p) trace_end = (uint32_t)std::strtoul(p + 1, nullptr, 0);
        }
        else if (std::strcmp(argv[i], "+trace_events=1") == 0 ||
                 std::strcmp(argv[i], "--trace-events") == 0) {
            trace_events = 1;
        }
    }
    Verilated::commandArgs(argc, argv);
    Vsoc_vtop* top = new Vsoc_vtop;
    top->trace_start = trace_start;
    top->trace_end = trace_end;
    top->trace_events = trace_events;
    std::printf("constructed\n");
    top->clk = 0;
    top->resetn = 0;
    top->eval();
    for (int i = 0; i < 10; i++) {
        top->clk = 1; top->eval();
        top->clk = 0; top->eval();
    }
    top->resetn = 1;
    uint64_t cycles = 0;
    const uint64_t max_cycles = 600000000ull;
    while (!top->exit_req && cycles < max_cycles) {
        top->clk = 1; top->eval();
        top->clk = 0; top->eval();
        cycles++;
        if ((cycles % 50000000ull) == 0) std::printf("progress cycles=%llu\n", (unsigned long long)cycles);
    }
    if (!top->exit_req) {
        std::printf("TIMEOUT after %llu cycles\n", (unsigned long long)cycles);
    } else {
        std::printf("DONE after %llu cycles (exit_code=%u)\n",
                    (unsigned long long)cycles, (unsigned)top->exit_code);
    }
    delete top;
    return 0;
}
