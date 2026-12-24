// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：50 MHz → 48 MHz（GW5A の PLL。比較 50 MHz、VCO 50×24＝1200 MHz、÷25）。48 MHz は fc85 の
// 16 MHz のちょうど 3 倍。tang20k/pll48.v と同じ口（common/fc85_core.v が使う。DR-250）。
// 2 台の版は ODIV を 24 にして 50 MHz を出し、1 台の時計を 48 MHz に間引く（common/fc85_twin.v。DR-283）。
`default_nettype none

module pll48 #(
    parameter integer ODIV = 25
) (
    input  wire clkin,
    output wire clkout,
    output wire lock
);
    PLL #(
        .FCLKIN("50"),
        .IDIV_SEL(1),
        .FBDIV_SEL(1),
        .MDIV_SEL(24),
        .ODIV0_SEL(ODIV),
        .CLKOUT0_EN("TRUE"),
        .CLKOUT1_EN("FALSE"), .CLKOUT2_EN("FALSE"), .CLKOUT3_EN("FALSE"), .CLKOUT4_EN("FALSE"),
        .CLKOUT5_EN("FALSE"), .CLKOUT6_EN("FALSE")
    ) pll (
        .CLKIN(clkin), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0), .ODSEL6(7'd0),
        .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0), .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0),
        .ENCLK0(1'b1), .ENCLK1(1'b0), .ENCLK2(1'b0), .ENCLK3(1'b0), .ENCLK4(1'b0), .ENCLK5(1'b0),
        .ENCLK6(1'b0),
        .SSCPOL(1'b0), .SSCON(1'b0), .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0),
        .LOCK(lock), .CLKOUT0(clkout), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
        .CLKOUT6(), .CLKFBOUT()
    );
endmodule

`default_nettype wire
