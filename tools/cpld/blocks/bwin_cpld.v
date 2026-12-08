// CPLD の試し（docs/impl/pcb.md §09、DR-208）：B 基板の 2 つの窓の解読と答え（tests/bports_hdl/temporal.v の
// module bwin）を ATF1508AS に入れる形。つなぎ方は bwin と同じで、部品の module（ttl.v の 74S260・74S138、
// bports_pal.v の BDC・BWQ・RMX）をそのまま使う。違いは次のとおり。
//
// - 74S03 の 1 つ目（AS の反転と引上げ R1）は内側の論理にし、2 つ目（IODTKN）は開放コレクタの出力（L か z）にする。
// - RMX の 3 状態は口でかける。Yosys は部品の module の中の 3 状態を、出力のピンの TRI に写さない。RMX には RHN を
//   L で渡して値だけを出させ、口で元の RHN が L の間だけ出す（RMX の式と同じ）。
// - D7–D0 は bwin で使わないので口にしない。上位の読出しは bd[15:8]。
`default_nettype none
module bwin_cpld (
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
    output wire [15:8] bd
);
    ttl_74s260 u260 (.a({a[11], a[10], a[9], a[8], a[7]}), .b({a[6], a[5], a[3], 1'b0, 1'b0}), .y1(z1), .y2(z2));

    wire vseln, rhn;
    bp_bdc u_bdc (.Y3N(y3n), .Y4N(y4n), .Z1(z1), .Z2(z2), .A4(a[4]), .A2(a[2]), .A1(a[1]), .RW(rw), .DOC(doc),
                  .ASN(asn), .VSELN(vseln), .RTWN(rtwn), .RTRN(rtrn), .RTCN(rtcn), .RTDN(rtdn), .RAN(ran),
                  .RDDN(rddn), .RHN(rhn));

    wire wc0, wc1, wc2, wpn, wq, asq;
    bp_bwq u_bwq (.clk(c16), .ce(1'b1), .PH1(ph1), .PH0(ph0), .ASN(asn), .VSELN(vseln), .UDSN(udsn), .LDSN(ldsn),
                  .RW(rw), .A4(a[4]), .A2(a[2]), .A1(a[1]), .Y3N(y3n), .WC0(wc0), .WC1(wc1), .WC2(wc2), .WPN(wpn),
                  .WQ(wq), .ASQ(asq));

    ttl_74s138 u138 (.sel({wc2, wc1, wc0}), .g1(1'b1), .g2an(wpn), .g2bn(1'b0), .yn(wsn));

    wire as_h = ~asn;                               // 74S03 の 1 つ目と引上げ R1
    assign iodtkn = (wq & as_h) ? 1'b0 : 1'bz;      // 74S03 の 2 つ目（開放コレクタ。引上げは A 基板）

    wire [15:8] bd_v;
    bp_rmx u_rmx (.RHN(1'b0), .RTCN(rtcn), .A4(a[4]), .A1(a[1]), .UNDA(unda), .HALF(half), .VCKS(vcks),
                  .UNDDN(unddn), .OVRN(ovrn), .UNDN(undn), .BD8(bd_v[8]), .BD9(bd_v[9]), .BD10(bd_v[10]),
                  .BD11(bd_v[11]), .BD12(bd_v[12]), .BD13(bd_v[13]), .BD14(bd_v[14]), .BD15(bd_v[15]));
    assign bd = rhn ? 8'bz : bd_v;
endmodule
