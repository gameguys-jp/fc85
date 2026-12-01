// MMI 67401（ttl.v の ttl_67401）の試験台：docs/parts/review-digital.md 付録 A.1 と emulator の fifo.rs と同じ
// ふるまい（満杯の SI は捨てる、空の SO は捨てて Q は前の語のまま、MR で空にして Q は 0）。
// 最後の行が RESULT PASS か RESULT FAIL。

`timescale 1ns / 1ns
`default_nettype none

module tb_67401;
    reg        mrn = 1'b1, si = 1'b0, so = 1'b0;
    reg  [3:0] d = 4'h0;
    wire [3:0] q;
    wire       ir, or_;
    integer    i, errors = 0;

    ttl_67401 dut (.mrn(mrn), .si(si), .so(so), .d(d), .q(q), .ir(ir), .or_(or_));

    task expect(input [8*24-1:0] name, input [7:0] have, input [7:0] want);
        if (have !== want) begin
            $display("MISMATCH %0s: %h, want %h (t=%0t)", name, have, want, $time);
            errors = errors + 1;
        end
    endtask

    task shift_in(input [3:0] v);
        begin
            d = v;
            #5 si = 1'b1;
            #5 si = 1'b0;
            #5;
        end
    endtask

    task shift_out;
        begin
            #5 so = 1'b1;
            #5 so = 1'b0;
            #5;
        end
    endtask

    initial begin
        #10;
        expect("empty: IR", ir, 1);
        expect("empty: OR", or_, 0);
        expect("empty: Q", q, 0);
        // 空の SO は捨てる
        shift_out;
        expect("empty SO: OR", or_, 0);
        expect("empty SO: Q", q, 0);
        // 1 語：すぐ先頭に見える
        shift_in(4'h5);
        expect("one: OR", or_, 1);
        expect("one: Q", q, 5);
        shift_out;
        expect("one out: OR", or_, 0);
        expect("one out: Q keeps", q, 5);
        // 64 語で満杯、65 語目は捨てる
        for (i = 0; i < 64; i = i + 1) begin
            expect("fill: IR", ir, 1);
            shift_in(i[3:0] ^ i[5:4]);
        end
        expect("full: IR", ir, 0);
        shift_in(4'hF);
        expect("full SI: IR", ir, 0);
        for (i = 0; i < 64; i = i + 1) begin
            expect("drain: OR", or_, 1);
            expect("drain: Q", q, i[3:0] ^ i[5:4]);
            shift_out;
            expect("drain: IR", ir, 1);
        end
        expect("drained: OR", or_, 0);
        expect("drained: Q keeps", q, 8'h0C);   // 最後に出した語（63 の 4'hF ^ 2'h3）
        // MR：空にして Q は 0
        shift_in(4'h9);
        shift_in(4'hA);
        mrn = 1'b0;
        #5;
        expect("MR: OR", or_, 0);
        expect("MR: IR", ir, 1);
        expect("MR: Q", q, 0);
        // MR の間の SI は捨てる
        shift_in(4'h3);
        expect("MR SI: OR", or_, 0);
        mrn = 1'b1;
        #5;
        shift_in(4'h7);
        expect("after MR: Q", q, 7);
        if (errors == 0) $display("RESULT PASS 67401");
        else $display("RESULT FAIL 67401 errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
