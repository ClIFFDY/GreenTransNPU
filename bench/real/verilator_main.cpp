#include "Vsoc_vtop.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>

double sc_time_stamp() { return 0.0; }

int main(int argc, char** argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    std::printf("main start\n");
    Verilated::commandArgs(argc, argv);
    Vsoc_vtop* top = new Vsoc_vtop;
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
