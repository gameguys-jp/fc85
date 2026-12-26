// SPDX-License-Identifier: CERN-OHL-P-2.0
// common/usb_fx.v の試験台：FT2232 の形の機器の模型（自分の時計は 0.2 % ずれる）を挿して、開く手順、値の 10 byte、読み取り、
// 断り（NAK）・無言・化けた返事からの立ち直り、抜き挿し、知らせが止まったときの 0 を確かめる。
// 検査の式は回路と別の書き方（上の桁から割る形）にしてある。
`timescale 1ns/1ps
`default_nettype none

module usb_fx_tb;
    parameter integer PPM = 2000;            // 機器の 1 bit の長さのずれ
    parameter integer FAST = 0;             // 1 なら逆に短い
    parameter integer MS = 3500;
    reg clk = 0;
    always #10.4167 clk = ~clk;
    reg [63:0] fx = 0;
    reg fx_t = 0;
    wire dp_o, dn_o, oe;
    wire [31:0] st;
    reg d_oe = 0, d_dp = 1, d_dn = 0, plug = 0;
    wire dp = oe ? dp_o : d_oe ? d_dp : plug;
    wire dn = oe ? dn_o : d_oe ? d_dn : 1'b0;
    usb_fx #(.MS(MS)) dut (.clk(clk), .rst(1'b0), .fx(fx), .fx_t(fx_t), .dp_i(dp), .dn_i(dn), .dp_o(dp_o), .dn_o(dn_o), .oe(oe), .st(st));

    integer errors = 0;
    task bad(input [1023:0] m); begin errors = errors + 1; $display("%0t ERROR %0s", $time, m); end endtask
    always @(posedge clk) if (oe && d_oe) bad("both drive");

    // ------------------------------------------------ 機器：1 つの包みを受ける
    localparam real T = 83.3333;
    real tb;
    reg [7:0] b [0:255];
    integer nb;
    reg pk_ok;
    task get(output reg got);               // 包みを 1 つ。got = 0 はリセット
        integer ones, k, z;
        reg last, bit_v, stop;
        reg [7:0] sh;
        realtime t0;
        begin
            nb = 0; pk_ok = 1; got = 1; ones = 0; k = 0; stop = 0; z = 0; sh = 0;
            wait (!plug || (dp === 1'b0));
            if (!plug) got = 0;
            else if (dn === 1'b0) begin                 // SE0：リセットか
                t0 = $realtime;
                wait (dp || dn || !plug);
                got = 0;
                if ($realtime - t0 < 2500) got = 1;
                pk_ok = 0;
            end else begin
                last = 1;
                #(tb * 0.5);
                while (!stop) begin
                    if (!dp && !dn) begin
                        stop = 1;
                        #(tb);
                        if (dp || dn) bad("short EOP");
                        #(tb);
                        if (!(dp && !dn)) bad("no J after EOP");
                    end else begin
                        bit_v = (dp == last);
                        last = dp;
                        if (ones == 6) begin
                            if (bit_v) begin pk_ok = 0; bad("bit stuffing"); end
                            ones = 0;
                        end else begin
                            ones = bit_v ? ones + 1 : 0;
                            sh = {bit_v, sh[7:1]};
                            k = k + 1;
                            if (k == 8) begin b[nb] = sh; nb = nb + 1; k = 0; end
                        end
                        // 変わり目に合わせ直す
                        fork : f
                            begin #(tb); disable f; end
                            begin @(dp); #(tb * 0.5); disable f; end
                        join
                    end
                end
                if (k != 0) bad("not whole bytes");
                if (b[0] != 8'h80) bad("sync");
                if (b[1][3:0] != ~b[1][7:4]) bad("pid");
            end
        end
    endtask
    function [15:0] c16(input integer from, input integer to);      // 上の桁から割る形
        integer i, j; reg [15:0] c; reg fb;
        begin
            c = 16'hFFFF;
            for (i = from; i < to; i = i + 1) for (j = 0; j < 8; j = j + 1) begin
                fb = c[15] ^ b[i][j];
                c = {c[14:0], 1'b0};
                if (fb) c = c ^ 16'h8005;
            end
            c = ~c;
            for (i = 0; i < 16; i = i + 1) c16[i] = c[15 - i];
        end
    endfunction
    function [4:0] c5(input [10:0] v);
        integer i; reg [4:0] c; reg fb;
        begin
            c = 5'h1F;
            for (i = 0; i < 11; i = i + 1) begin
                fb = c[4] ^ v[i];
                c = {c[3:0], 1'b0};
                if (fb) c = c ^ 5'h05;
            end
            c = ~c;
            for (i = 0; i < 5; i = i + 1) c5[i] = c[4 - i];
        end
    endfunction
    // ------------------------------------------------ 機器：包みを 1 つ出す（o[0..n-1]。data なら検査を付ける）
    reg [7:0] o [0:255];
    task put(input integer n, input reg data, input reg spoil);
        integer i, j, ones, m; reg [15:0] c; reg fb, v;
        begin
            m = n;
            if (data) begin
                for (i = 1; i < n; i = i + 1) b[100 + i] = o[i];
                c = c16(101, 100 + n);
                o[n] = c[7:0]; o[n + 1] = c[15:8]; m = n + 2;
            end
            if (spoil) o[1] = o[1] ^ 8'h04;
            #(tb * 3);
            d_dp = 1; d_dn = 0; d_oe = 1; ones = 0;
            for (i = -1; i < m; i = i + 1) for (j = 0; j < 8; j = j + 1) begin
                v = (i < 0) ? (j == 7) : o[i][j];
                if (!v) begin d_dp = !d_dp; d_dn = !d_dn; ones = 0; end else ones = ones + 1;
                #(tb);
                if (ones == 6) begin d_dp = !d_dp; d_dn = !d_dn; ones = 0; #(tb); end
            end
            d_dp = 0; d_dn = 0; #(tb * 2);
            d_dp = 1; #(tb);
            d_oe = 0;
        end
    endtask

    // ------------------------------------------------ 機器のふるまい
    reg [6:0] adr = 0, adr_n = 0;
    reg cfg = 0, tog_o = 0, tog_i = 0, set_up = 0;
    integer n_ctl = 0, n_set = 0, n_sof = 0, n_in = 0, n_rst = 0, rnd = 3, k, gone;
    reg [63:0] last_set = 0, log0 [0:15];
    reg [10:0] fr_l;
    reg have_fr = 0, got;
    reg [7:0] x;
    reg [8*24-1:0] line;
    integer lp = 0, faults = 1;
    reg [10:0] tk;
    initial begin
        tb = T * (1.0 + (FAST ? -1.0 : 1.0) * PPM / 1.0e6);
        forever begin
            get(got);
            if (!got) begin
                adr = 0; cfg = 0; tog_o = 0; tog_i = 0; n_ctl = 0; have_fr = 0; lp = 0;
                if (plug) n_rst = n_rst + 1; else wait (plug);
            end else if (pk_ok) begin
                tk = {b[3][2:0], b[2]};
                if (b[1] == 8'hA5 || b[1] == 8'h2D || b[1] == 8'hE1 || b[1] == 8'h69) begin
                    if (nb != 4) bad("token length");
                    if (b[3][7:3] != c5(tk)) bad("crc5");
                end
                if (b[1] == 8'hA5) begin
                    n_sof = n_sof + 1;
                    if (have_fr && tk != fr_l + 11'd1) bad("frame number");
                    fr_l = tk; have_fr = 1;
                end else if (b[1] == 8'h2D && tk[6:0] == adr) begin
                    if (tk[10:7] != 0) bad("setup endpoint");
                    get(got);
                    if (b[1] != 8'hC3 || nb != 12 || {b[11], b[10]} != c16(2, 10)) bad("setup data");
                    if (faults && $random(rnd) % 4 == 0) ;                    // 無言
                    else begin
                        log0[n_ctl] = {b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9]};
                        set_up = 1;
                        o[0] = 8'hD2; put(1, 0, 0);
                    end
                end else if (b[1] == 8'h69 && tk[6:0] == adr && tk[10:7] == 0) begin
                    if (!set_up) bad("status without setup");
                    if (faults && $random(rnd) % 3 == 0) begin o[0] = 8'h5A; put(1, 0, 0); end
                    else begin
                        o[0] = 8'h4B; put(1, 1, 0);
                        get(got);
                        if (b[1] != 8'hD2) bad("no ack for the status");
                        if (log0[n_ctl][63:48] == 16'h0005) adr = log0[n_ctl][46:40];
                        if (log0[n_ctl][63:48] == 16'h0009) cfg = 1;
                        n_ctl = n_ctl + 1; set_up = 0;
                    end
                end else if (b[1] == 8'hE1 && tk[6:0] == adr) begin
                    if (!cfg || tk[10:7] != 4) bad("out endpoint");
                    get(got);
                    if (nb != 14 || {b[13], b[12]} != c16(2, 12)) bad("out data");
                    if (b[1] != (tog_o ? 8'h4B : 8'hC3)) begin
                        o[0] = 8'hD2; put(1, 0, 0);                        // もう受けた組：返事だけ
                    end else if (faults && $random(rnd) % 5 == 0) begin o[0] = 8'h5A; put(1, 0, 0); end
                    else begin
                        x = 0;
                        for (k = 2; k < 11; k = k + 1) x = x + b[k];
                        if (b[2] != 8'hC5 || b[11] != x) bad("frame of values");
                        last_set = {b[10], b[9], b[8], b[7], b[6], b[5], b[4], b[3]};
                        n_set = n_set + 1; tog_o = !tog_o;
                        if (!(faults && $random(rnd) % 6 == 0)) begin o[0] = 8'hD2; put(1, 0, 0); end    // ときどき返事をなくす
                    end
                end else if (b[1] == 8'h69 && tk[6:0] == adr) begin
                    if (!cfg || tk[10:7] != 3) bad("in endpoint");
                    if ($random(rnd) % 3 == 0) begin o[0] = 8'h5A; put(1, 0, 0); end
                    else begin
                        x = last_set[7:0] ^ last_set[15:8] ^ last_set[23:16] ^ last_set[31:24] ^ last_set[39:32] ^ last_set[47:40] ^ last_set[55:48] ^ last_set[63:56];
                        line = {"re=FFFF u=1/", hx(x[7:4]), hx(x[3:0]), " H 0000\r\n"};
                        o[0] = tog_i ? 8'h4B : 8'hC3; o[1] = 8'h01; o[2] = 8'h60;
                        for (k = 0; k < 5; k = k + 1) o[3 + k] = line[8 * (22 - (lp + k) % 23) +: 8];
                        got = faults && $random(rnd) % 6 == 0;
                        put(8, 1, got);
                        if (got) begin if (listen_ack(0)) bad("ack for a spoilt packet"); end
                        else begin
                            get(got);
                            if (b[1] != 8'hD2) bad("no ack for the data");
                            tog_i = !tog_i; lp = (lp + 5) % 23; n_in = n_in + 1;
                        end
                    end
                end
            end
        end
    end
    function [7:0] hx(input [3:0] v); hx = v < 10 ? "0" + v : "A" + v - 10; endfunction
    function listen_ack(input integer q); listen_ack = 0; endfunction

    task say(input [63:0] v); begin fx = v; #100 fx_t = !fx_t; end endtask
    task expect_set(input [63:0] v, input integer ms);
        integer i;
        begin
            for (i = 0; i < ms && last_set != v; i = i + 1) #(MS * 20.8333);
            if (last_set != v) begin bad("value did not arrive"); $display("  got %h want %h", last_set, v); end
        end
    endtask
    integer n0, i;
    initial begin
        if (c5(11'd1) != 5'h1D || c5(11'd0) != 5'h02) bad("the bench's crc5");
        b[2]=8'h80; b[3]=8'h06; b[4]=0; b[5]=1; b[6]=0; b[7]=0; b[8]=8'h40; b[9]=0;
        if (c16(2, 10) != 16'h94DD) bad("the bench's crc16");
        #200000 plug = 1;
        for (i = 0; i < 1500 && st[2:0] != 5; i = i + 1) #(MS * 20.8333);
        $display("open: state %0d after %0d ms, resets %0d, requests %0d", st[2:0], i, n_rst, n_ctl);
        if (n_ctl != 10) bad("number of requests");
        if (log0[0] != 64'h0005_0100_0000_0000) bad("set address");
        if (log0[1] != 64'h0009_0100_0000_0000) bad("set configuration");
        if (log0[2] != 64'h4000_0000_0200_0000) bad("reset of the port");
        if (log0[6] != 64'h4003_1A00_0200_0000) bad("baud rate");
        if (log0[7] != 64'h4004_0800_0200_0000) bad("8N1");
        if (log0[8] != 64'h4002_0000_0200_0000) bad("flow control");
        if (log0[3] != 64'h4000_0100_0200_0000 || log0[4] != 64'h4000_0200_0200_0000) bad("purge");
        if (log0[5] != 64'h4009_1000_0200_0000) bad("latency");
        if (log0[9] != 64'h4001_0303_0200_0000) bad("DTR and RTS");
        say(64'h0807060504030201); expect_set(64'h0807060504030201, 40);
        say(64'hFFFFFFFFFFFFFFFF); expect_set(64'hFFFFFFFFFFFFFFFF, 40);     // 1 が続く：挟む 0
        say(64'h00FF00FC7E3F7FFE); expect_set(64'h00FF00FC7E3F7FFE, 40);
        for (i = 0; i < 25; i = i + 1) begin
            say({$random(rnd), $random(rnd)}); expect_set(fx, 60);
        end
        #(MS * 20.8333 * 200);
        x = fx[7:0] ^ fx[15:8] ^ fx[23:16] ^ fx[31:24] ^ fx[39:32] ^ fx[47:40] ^ fx[55:48] ^ fx[63:56];
        if (st[15:8] != x || !st[3]) bad("the report was not read");
        n0 = n_set; #(MS * 20.8333 * 160);
        $display("steady: %0d sets in 160 ms, %0d reads, %0d frames", n_set - n0, n_in, n_sof);
        if (n_set - n0 < 7) bad("too few sets");
        expect_set(64'd0, 1200);                                             // 知らせが止まれば 0
        plug = 0; #(MS * 20.8333 * 30);
        if (st[2:0] != 1) bad("still running without a device");
        plug = 1;
        for (i = 0; i < 1500 && st[2:0] != 5; i = i + 1) #(MS * 20.8333);
        if (st[2:0] != 5) bad("did not open again");
        faults = 0;
        say(64'h1122334455667788); expect_set(64'h1122334455667788, 40);
        $display("usb_fx: ppm %0d fast %0d, errors %0d, st %h  %0s", PPM, FAST, errors, st, errors ? "RESULT FAIL" : "RESULT PASS");
        $finish;
    end
endmodule

`default_nettype wire
