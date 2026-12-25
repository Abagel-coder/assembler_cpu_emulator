// A board's top level (fpga/) in Verilator behind a pseudo-terminal, standing in
// for the board: tools/load.py talks to the terminal as it would to the board's
// serial port. sim/rPLL.v passes the clock pin through, so the board's serial
// port moves one bit every CLKS_PER_BIT cycles of the pin, which the build sets
// to match the top level, as it does BTN_IDLE, the level of the released button.
// Prints the terminal's path, then runs until it is killed.
//   soc_pty_<board>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>

#include <fcntl.h>
#include <termios.h>
#include <unistd.h>

#include "Vboard.h"
#include "verilated.h"

#if !defined CLKS_PER_BIT || !defined BTN_IDLE
#error "build with -DCLKS_PER_BIT=N and -DBTN_IDLE=0 or 1, as the board's top level has them"
#endif

int main(int argc, char **argv) {
    const int term = posix_openpt(O_RDWR | O_NOCTTY);
    if (term < 0 || grantpt(term) != 0 || unlockpt(term) != 0) {
        perror("soc_pty: pseudo-terminal");
        return 1;
    }
    const char *name = ptsname(term);
    // Keep the other end open and raw, so the terminal lasts from one client to
    // the next and never echoes what the SoC sends back to it.
    const int side = open(name, O_RDWR | O_NOCTTY);
    struct termios t;
    if (side < 0 || tcgetattr(side, &t) != 0) {
        perror("soc_pty: pseudo-terminal");
        return 1;
    }
    cfmakeraw(&t);
    tcsetattr(side, TCSANOW, &t);
    fcntl(term, F_SETFL, O_NONBLOCK);
    printf("%s\n", name);
    fflush(stdout);

    VerilatedContext ctx;
    ctx.commandArgs(argc, argv);
    Vboard board{&ctx};
    board.clk = 0;
    board.btn = BTN_IDLE;
    board.uart_rx = 1;
    auto tick = [&board] {
        board.clk = 1;
        board.eval();
        board.clk = 0;
        board.eval();
    };

    std::deque<uint8_t> in, out;    // bytes from the terminal to rx, and from tx to the terminal
    unsigned rx_frame = 0, tx_byte = 0;
    int rx_bit = -1, rx_left = 0;   // rx_bit: the frame bit on the line, -1 when idle
    int tx_bit = -1, tx_left = 0;   // tx_bit: the data bit sampled next, -1 when idle
    uint64_t quiet = 0;             // cycles since either line last moved
    for (uint64_t cycle = 0;; cycle++) {
        if (cycle % 1024 == 0) {
            uint8_t buf[256];
            const ssize_t n = read(term, buf, sizeof buf);
            for (ssize_t i = 0; i < n; i++) in.push_back(buf[i]);
            while (!out.empty() && write(term, &out.front(), 1) == 1) out.pop_front();
            // Waiting for a program (LED0 off): give the CPU back.
            if (quiet > (1u << 20) && in.empty() && out.empty() && board.led0) usleep(1000);
        }

        if (rx_bit < 0 && !in.empty()) {
            rx_frame = 0x200u | static_cast<unsigned>(in.front()) << 1;   // start, 8 data, stop
            in.pop_front();
            rx_bit = 0;
            rx_left = CLKS_PER_BIT;
        }
        board.uart_rx = rx_bit < 0 ? 1 : rx_frame >> rx_bit & 1;
        tick();
        if (rx_bit >= 0 && --rx_left == 0) {
            rx_left = CLKS_PER_BIT;
            if (++rx_bit == 10) rx_bit = -1;
        }

        // Find each start bit on tx, then sample every bit in its middle.
        if (tx_bit < 0) {
            if (!board.uart_tx) {
                tx_bit = 0;
                tx_byte = 0;
                tx_left = CLKS_PER_BIT + CLKS_PER_BIT / 2;
            }
        } else if (--tx_left == 0) {
            if (tx_bit < 8) {
                tx_byte |= (board.uart_tx & 1u) << tx_bit++;
                tx_left = CLKS_PER_BIT;
            } else {
                out.push_back(static_cast<uint8_t>(tx_byte));
                tx_bit = -1;
            }
        }
        quiet = rx_bit < 0 && tx_bit < 0 ? quiet + 1 : 0;
    }
}
