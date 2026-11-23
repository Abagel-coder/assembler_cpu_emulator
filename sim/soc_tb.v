// Drives soc over its serial pins as a host would: sends a program image and
// its console input, then copies what the SoC sends to stdout until 0x00. A
// second program, if given, is sent after that. RAM starts out filled with
// nonzero words, so a program sees zeros only where the loader cleared it.
//   vvp build/soc.vvp +hex=<program.hex> [+in=<input>] [+hex2=... +in2=...] [+max_cycles=N]
module soc_tb;
    localparam CLKS_PER_BIT = 8;
    localparam [31:0] STDERR = 32'h8000_0002;

    reg            clk = 1'b0;
    reg            rst = 1'b1;
    reg            rx  = 1'b1;
    wire           tx, running;
    reg  [31:0]    image [0:16383];
    reg  [7:0]     input_bytes [0:65535];
    reg  [8*256:1] hexfile, infile;
    reg  [7:0]     rbyte;
    integer        words, n_in, i, k, fd, c, ends = 0, cycles = 0, max_cycles;

    soc #(.CLKS_PER_BIT(CLKS_PER_BIT)) dut (
        .clk(clk), .rst(rst), .rx(rx), .tx(tx), .running(running)
    );

    always #5 clk = ~clk;

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > max_cycles) begin
            $fdisplay(STDERR, "no 0x00 after %0d cycles", max_cycles);
            $finish(0);
        end
    end

    task send(input [7:0] b);
        begin
            rx = 1'b0;
            repeat (CLKS_PER_BIT) @(negedge clk);
            for (k = 0; k < 8; k = k + 1) begin
                rx = b[k];
                repeat (CLKS_PER_BIT) @(negedge clk);
            end
            rx = 1'b1;
            repeat (CLKS_PER_BIT) @(negedge clk);
        end
    endtask

    // Sends the program in hexfile, without its trailing zero words, and the
    // bytes of infile.
    task load(input has_input);
        begin
            $readmemh(hexfile, image);
            words = 16384;
            while (words > 1 && image[words - 1] == 32'd0) words = words - 1;
            n_in = 0;
            if (has_input) begin
                fd = $fopen(infile, "rb");
                c = $fgetc(fd);
                while (c != -1) begin
                    input_bytes[n_in] = c;
                    n_in = n_in + 1;
                    c = $fgetc(fd);
                end
                $fclose(fd);
            end
            send("L");
            send(words[7:0]);
            send(words[15:8]);
            for (i = 0; i < words; i = i + 1) begin
                send(image[i][7:0]);
                send(image[i][15:8]);
                send(image[i][23:16]);
                send(image[i][31:24]);
            end
            send(n_in[7:0]);
            send(n_in[15:8]);
            for (i = 0; i < n_in; i = i + 1) send(input_bytes[i]);
        end
    endtask

    // Receiver: find the start bit, then sample each bit in its middle.
    always begin
        @(negedge tx);
        repeat (CLKS_PER_BIT / 2) @(negedge clk);
        repeat (8) begin
            repeat (CLKS_PER_BIT) @(negedge clk);
            rbyte = {tx, rbyte[7:1]};
        end
        repeat (CLKS_PER_BIT) @(negedge clk);
        if (rbyte == 8'h00) ends = ends + 1;
        else $write("%c", rbyte);
    end

    initial begin
        if (!$value$plusargs("hex=%s", hexfile)) begin
            $fdisplay(STDERR, "usage: vvp soc.vvp +hex=<program.hex> [+in=<input>] [+hex2=... +in2=...]");
            $finish(0);
        end
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 50000000;
        for (i = 0; i < 16384; i = i + 1) dut.ram[i] = 32'hA5A5_0000 | i;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        load($value$plusargs("in=%s", infile));
        wait (ends == 1);
        if ($value$plusargs("hex2=%s", hexfile)) begin
            load($value$plusargs("in2=%s", infile));
            wait (ends == 2);
        end
        $finish(0);
    end
endmodule
