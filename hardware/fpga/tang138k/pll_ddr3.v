// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：50 MHz → 400 MHz（DDR3 の memory_clk。比較 50 MHz、VCO 50×16＝800 MHz、÷2）。CLKOUT2 を
// 使い、DDR3 の IP の pll_stop で ENCLK2 を止める（Gowin の IP の生成器が作る PLL と同じ分け方。CLKOUT0 も
// 400 MHz で出すが使わない）。生成器の PLL は ICP・LPF を PLL_INIT で動的に探すが、ここは pll48.v と同じく
// 静的にする（板で較正と全体の読み書きが通ることを確かめた。docs/impl/fpga.md）。
`default_nettype none

module pll_ddr3 (
    input  wire clkin,
    input  wire enclk2,             // DDR3 の IP の pll_stop
    output wire clkout2,            // 400 MHz
    output wire lock
);
    PLL #(
        .FCLKIN("50"),
        .IDIV_SEL(1),
        .FBDIV_SEL(1),
        .MDIV_SEL(16),
        .ODIV0_SEL(2),
        .ODIV2_SEL(2),
        .CLKOUT0_EN("TRUE"), .CLKOUT1_EN("FALSE"), .CLKOUT2_EN("TRUE"), .CLKOUT3_EN("FALSE"),
        .CLKOUT4_EN("FALSE"), .CLKOUT5_EN("FALSE"), .CLKOUT6_EN("FALSE")
    ) PLL_inst (
        .CLKIN(clkin), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0), .ODSEL6(7'd0),
        .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0), .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0),
        .ENCLK0(1'b1), .ENCLK1(1'b0), .ENCLK2(enclk2), .ENCLK3(1'b0), .ENCLK4(1'b0), .ENCLK5(1'b0),
        .ENCLK6(1'b0),
        .SSCPOL(1'b0), .SSCON(1'b0), .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0),
        .LOCK(lock), .CLKOUT0(), .CLKOUT1(), .CLKOUT2(clkout2), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
        .CLKOUT6(), .CLKFBOUT()
    );
endmodule

`default_nettype wire
