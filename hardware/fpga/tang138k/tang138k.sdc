# SPDX-License-Identifier: CERN-OHL-P-2.0
# Tang Mega 138K Dock の時間の制約。クロック（50 MHz の水晶と PLL・CLKDIV の出口）は Gowin が板の制約と PLL の
# 設定から導くので書かない。ここでは、間に合わない道を全部見られるように、報告する道の数を増やす（DR-250）。
report_timing -setup -max_paths 300 -max_common_paths 1
report_timing -hold -max_paths 300 -max_common_paths 1
