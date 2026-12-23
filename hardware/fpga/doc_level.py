# SPDX-License-Identifier: CERN-OHL-P-2.0
"""ES5503 の音量の特性（emulator/crates/chips/src/es5503.rs の volume_level と同じ式。台帳 ES5503.md §4.5 [V]）の表
common/doc_level.v を作る（DR-274）。

    py hardware/fpga/doc_level.py [--check]
"""
import math
import os
import sys

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "common", "doc_level.v")
KNEE, WIDTH, POWER, LEAK = 22.1, 2.77, 1.104, 0.0042


def levels():
    """音量 0〜255 の大きさ（音量 255 で 255×256、0 で 0。1〜21 は負）。"""
    def g(v):
        return (WIDTH * math.log1p(math.exp((v - KNEE) / WIDTH))) ** POWER
    k = (1 + LEAK) / g(255)
    return [0] + [math.floor((g(v) * k - LEAK) * 255 * 256 + 0.5) for v in range(1, 256)]


def verilog():
    rows = "".join(f"            8'd{v}: level = {'-' if n < 0 else ''}17'sd{abs(n)};\n" for v, n in enumerate(levels()))
    return f"""// SPDX-License-Identifier: CERN-OHL-P-2.0
// ES5503 の音量の特性：音量 0〜255 の大きさ（255 で 255×256。小さい音量はほとんど通らず、1〜21 はわずかに反転する）[V]。
// hardware/fpga/doc_level.py が作る。手で直さない。
`default_nettype none

module doc_level (
    input  wire [7:0]         vol,
    output reg  signed [16:0] level
) /* synthesis syn_romstyle = "distributed_rom" */;
    always @*
        case (vol)
{rows}        endcase
endmodule

`default_nettype wire
"""


if __name__ == "__main__":
    if "--check" in sys.argv:
        with open(OUT, encoding="utf-8") as f:
            sys.exit(f.read() != verilog())
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write(verilog())
