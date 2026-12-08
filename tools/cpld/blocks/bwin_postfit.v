// fitter が書いた bwin_cpld の模型（.vo）を、tests/bports_hdl/temporal.v の module bwin と同じ口でつなぐ
// （tools/cpld/fit.py の突き合わせ）。.vo の口はビットごとで、番地は a[1] が A_0、上位の読出しは bd[8] が bd_0。
// D7–D0 は出さない。
`timescale 1ns / 1ps
`default_nettype wire
module bwin (
    input  wire        c16,
    input  wire        ph1,
    input  wire        ph0,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [11:1] a,
    input  wire        y3n,
    input  wire        y4n,
    input  wire        doc,
    input  wire        unda,
    input  wire        half,
    input  wire        vcks,
    input  wire        unddn,
    input  wire        ovrn,
    input  wire        undn,
    output wire        iodtkn,
    output wire [7:0]  wsn,
    output wire        rtwn,
    output wire        rtrn,
    output wire        rtcn,
    output wire        rtdn,
    output wire        ran,
    output wire        rddn,
    output wire        z1,
    output wire        z2,
    inout  wire [15:0] bd
);
    bwin_cpld u (
        .undn(undn), .ovrn(ovrn), .unddn(unddn), .vcks(vcks), .half(half), .unda(unda), .doc(doc),
        .y4n(y4n), .y3n(y3n),
        .A_10(a[11]), .A_9(a[10]), .A_8(a[9]), .A_7(a[8]), .A_6(a[7]), .A_5(a[6]), .A_4(a[5]), .A_3(a[4]),
        .A_2(a[3]), .A_1(a[2]), .A_0(a[1]),
        .rw(rw), .ldsn(ldsn), .udsn(udsn), .asn(asn), .ph0(ph0), .ph1(ph1), .c16(c16),
        .bd_7(bd[15]), .bd_6(bd[14]), .bd_5(bd[13]), .bd_4(bd[12]), .bd_3(bd[11]), .bd_2(bd[10]), .bd_1(bd[9]),
        .bd_0(bd[8]),
        .z2(z2), .z1(z1), .rddn(rddn), .ran(ran), .rtdn(rtdn), .rtcn(rtcn), .rtrn(rtrn), .rtwn(rtwn),
        .wsn_7(wsn[7]), .wsn_6(wsn[6]), .wsn_5(wsn[5]), .wsn_4(wsn[4]), .wsn_3(wsn[3]), .wsn_2(wsn[2]),
        .wsn_1(wsn[1]), .wsn_0(wsn[0]),
        .iodtkn(iodtkn));
endmodule
