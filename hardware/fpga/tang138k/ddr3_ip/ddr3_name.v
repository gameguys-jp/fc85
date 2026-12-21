// SPDX-License-Identifier: CERN-OHL-P-2.0
// Gowin の DDR3 の IP の名前（top の module の名前と、IP の中の名前の作り方。Gowin の生成器と同じ形）。
`define module_name_ddr DDR3_Memory_Interface_Top

`define getname(oriName,tmodule_name) \~oriName.tmodule_name
