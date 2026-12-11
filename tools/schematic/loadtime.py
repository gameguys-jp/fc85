"""容量による遅れの増しを、時間の予算に足して確かめる（OI-134。pcb.md §05 の 9）。

    py tools/schematic/loadtime.py                    # 余裕の小さい行に、経路の上の出力の遅れの増しを足した表
    py tools/schematic/loadtime.py --part input:IRD   # 1 つの部品が駆動するネットと遅れの増し

遅れの増しは review.py の 7（io.toml の cl・kpf。典型の曲線の傾きを資料の最大に足す [P]）。各ブロックの道具
（tools/<ブロック>/*_logic.py）の budget() を、68000 のクロックの遅れ T_DIV に CLK8 の遅れの増しを足して回し直し、
行ごとに書いた経路の上の出力（ROWS）の遅れの増しを引く。T_DIV が両側に出る行は打ち消し合う。hostbus.md と
fabric.md の表は道具がないので、余裕をここに書く。

ROWS の駆動の書き方：
  「基板:記号か PAL の名前」          その部品の出力の全部で最も大きい値
  「基板:記号か PAL の名前>正規表現」  その出力のうち、系のネットのどれかの名前が正規表現に合うもの
  「@基板:正規表現」                  その基板の名前が合うネットの、どの駆動でも最も大きい値（バスは駆動を名指す）
正規表現は名前の全体に合わせる。前に「rise:」を付けると、開放コレクタのネットの引上げでの立上り（0.4 V → 2.0 V）。
「-」を付けると、その遅れの増しは余裕を増やす側（保持や競争の行の、早く変わってはいけない側）で、数えない（最小の遅れは
資料にない）。「T_DIV」は道具のない表の行で、遅れの側にだけ t_div があるもの。「LAG_IN」は入力基板の CLK8 が 68000 の
CLK8 より遅れる分（入力基板の行の SKEW は配線とコネクタの分で、負荷の差は含まない）。
道具の行で余裕が LIMIT より小さいのに ROWS にないものは、終わりに並べる（見落としを防ぐ）。
"""
import argparse
import importlib.util
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import review  # noqa: E402

ROOT = HERE.parents[1]
LIMIT = 30.0          # これより余裕の小さい道具の行は、ROWS に経路を書く
CLK8 = '@a:CLK8'          # 68000 の CLK（A 基板の名前で選ぶ。系のネットの名前は入力基板の CLK8 にも合う）    # 68000 のクロック（74S74）。T_DIV に足す
CLK8_IN = '@input:CLK8'   # 入力基板の CLK8（LAG_IN）

BLOCKS = {
    'bports': 'tools/bports/bports_logic.py',
    'docboard': 'tools/docboard/docboard_logic.py',
    'dspboard': 'tools/dspboard/dspboard_logic.py',
    'input': 'tools/input/input_logic.py',
    'staging': 'tools/staging/staging_logic.py',
    'video': 'tools/video/video_logic.py',
    'output': 'tools/video/output_logic.py',
}

# (ブロック, 記号, [駆動], 注)。道具のないブロック（hostbus.md §09、fabric.md §03 の表）は (ブロック, 記号, 余裕, [駆動], 経路)。
# 駆動を書かない行は、経路の出力の遅れの増しがどれも 0.3 ns 未満か、保持・幅・衝突の目安の行（注に書く）。
HOLD = '保持・幅・衝突の目安の行（遅れの増しは余裕を増やすか、両側に効く）'
AS_B = ['a:U201>ASN', 'a:U79>BASN']                  # 68000 の AS → 74LS244 → B・DSP・入力基板
DS_B = ['a:U201>[UL]DSN', 'a:U79>B[UL]DSN']
DTACK = 'a:U18>DTACKN'
ROWS = [
    # ---- B 基板の 2 つの窓と Temporal（bports）
    ('bports', 'w_wc', ['a:U201>ASN', 'a:U5>WIN_N3', 'a:U80>Y3N'], ''),
    ('bports', 'w_asq', AS_B, ''),
    ('bports', 'w_ds', DS_B, ''),
    ('bports', 'w_dtack', ['b:BWQ>WQ', 'b:U206>IODTKN', DTACK], 'CPU の縁の t_div は 0 とした（CLK8 の遅れの増しは余裕を増やすが数えない）'),
    ('bports', 't_rd_sel', ['b:TIM>PH0', 'temporal:U21>SELN', '@temporal:CSN\\d', 'b:U56>FD\\d+'], ''),
    ('bports', 't_rd_addr', ['b:TIM>PH0', 'temporal:U21>SEL', '@temporal:MA\\d+', 'b:U56>FD\\d+'], ''),
    ('bports', 't_rd_inc', ['temporal:U18', '@temporal:CSRN\\d', '@temporal:CSN\\d', 'b:U56>FD\\d+'],
     'U18 は R の上位 4 bit の 74S163'),
    ('bports', 't_rd_inc_a', ['@temporal:R([0-9]|1[01])', '@temporal:MA\\d+', 'b:U56>FD\\d+'], ''),
    ('bports', 't_hold', ['temporal:TB>HOLD', '@temporal:CSWN\\d', '@temporal:CSN\\d'], ''),
    ('bports', 's_bs2', ['b:TIM>PH0', 'b:U213>BS2'], ''),
    ('bports', 's_si', ['b:TIM>WPHN', 'b:STB1>SI5|SID'], 'STB1 の q3 の印は TIM の WPHN'),
    ('bports', 'c_en', ['b:APS>CEN5N', 'b:DSQ>CEN2N'], '74S169 の RCO の線は 0.3 ns 未満'),
    ('bports', 'c_ud', ['b:APS', 'b:DSQ>UD2'], ''),
    ('bports', 'd_or', ['b:DSQ>SO2', '@b:OR2X\\d', 'b:U55>OR2'], ''),
    ('bports', 't_wr_cs', ['b:TIM>PH0', 'temporal:U21', '@temporal:MA\\d+', '@temporal:CSWN\\d', '@temporal:CSN\\d'],
     '/WE↓（T6WN）の側は最小なので数えない。SEL の道と W の道の両方の増しを足した'),
    ('bports', 'w_strobe', ['b:BWQ>WPN', 'b:U205>T[WCR]N'], ''),
    ('bports', 'p_ir5', ['b:STB1>SI5', 'b:HLF>IR5'], ''),
    ('bports', 't_clr', ['temporal:TA', 'temporal:TB'], ''),
    ('bports', 's_btg', ['LAG_B'], 'B の CLK8 が 68000 の CLK8 と別の線なら、その遅れの増し'),
    ('bports', 'p_ir2', ['b:STB1>SID', 'b:U55>RDY2'], ''),
    ('bports', 't_wr_rec', ['b:STB1>T6WN'], ''),
    ('bports', 't_iw', ['temporal:TA', 'temporal:TB'], ''),
    # ---- DOC 子基板（docboard）
    ('docboard', 'x_dram_off', [], HOLD + '。前からの負（docboard.md §06）'),
    ('docboard', 'b_tdh', [], HOLD + '。前からの負（docboard.md §06）'),
    ('docboard', 'x_ad_off', [], HOLD + '。前からの負（docboard.md §06）'),
    ('docboard', 'x_a_off', [], HOLD + '。前からの負（docboard.md §06）'),
    ('docboard', 'x_a_on', [], HOLD + '。前からの負（docboard.md §06）'),
    ('docboard', 'r_hold', [], HOLD),
    ('docboard', 'r_row_p2a', ['doc:U38>CASW', 'doc:U1>AD\\d', 'doc:U14', '@doc:MA\\d'], ''),
    ('docboard', 'r_col', ['doc:U38>RASB', 'doc:U13>MUX', '@doc:MA\\d'], ''),
    ('docboard', 'r_a8', [], HOLD),
    ('docboard', 'b_rd_hold', [], HOLD),
    # ---- DSP 子基板（dspboard）
    ('dspboard', 'o_release', [], HOLD + '。前からの負（特性値。dspboard.md §07）'),
    ('dspboard', 'i_release', [], HOLD + '。前からの負（特性値。dspboard.md §07）'),
    ('dspboard', 'w_asq', AS_B, ''),
    ('dspboard', 'w_ds', DS_B, ''),
    ('dspboard', 't_wr', ['dsp:U18>RAMWEN', '-dsp:U20'],
     '番地の 74LS157 の遅れの増しは典型の側で、数えない。' + HOLD + '。番地の道の最小の遅れに頼る保持で、v1 は回路を変えず、'
     '作った基板で測る [V]（DR-217）'),
    ('dspboard', 'o_sel', ['dsp:U19', 'dsp:DIB>WSELN'], ''),
    ('dspboard', 't_cw', ['dsp:U18>RAMWEN', 'dsp:DIA', 'dsp:U18>RAMCSN'], ''),
    ('dspboard', 'o_hold', ['dsp:U18>RAMWEN', 'dsp:U15>W[12]N'], ''),
    ('dspboard', 'o_ps1', ['dsp:U18>RAMWEN', 'dsp:U15>W1N', 'dsp:U33'], ''),
    ('dspboard', 'i_tick', ['dsp:DSY>TICK', 'dsp:U35>DD\\d+'], ''),
    ('dspboard', 'p_or4', ['b:STB1>SO4', 'dsp:U54'], ''),
    ('dspboard', 'w_dtack', ['dsp:DBQ>WQ', 'dsp:U17>IODTKN', DTACK], ''),
    ('dspboard', 's_rs', ['dsp:U40>CLKOUTB', 'dsp:U13>CLKOUTN', 'dsp:DRS>RSN'], ''),
    ('dspboard', 'w_psen', ['a:U201>ASN', 'a:ADEC0>PRGSN', 'a:U80>BPRGSN', 'dsp:DBC>PSEN'], ''),
    ('dspboard', 'p_wp', [], HOLD),
    ('dspboard', 't_dh', ['dsp:U18>RAMWEN'], ''),
    ('dspboard', 'p_ir3', ['b:STB1>SI3', 'dsp:U53'], ''),
    ('dspboard', 'f_cs', ['dsp:U18>RAMCSN', 'dsp:U2>DD\\d+'], ''),
    ('dspboard', 'o_dec', ['@dsp:DAB\\d+'], ''),
    ('dspboard', 's_bio', ['dsp:DSY>BIO|INTN'], ''),
    ('dspboard', 'o_si_su', ['dsp:U18>RAMWEN', 'dsp:U15>W1N', 'dsp:U29'], ''),
    # ---- 入出力の部（input。A 基板と入力基板）
    ('input', 'r_status', ['input:IRQ', 'input:U23>D\\d+', 'LAG_IN'], 'U23 は D0・D1・D3 の 74S257（DR-214）'),
    ('input', 'w_dtack', ['input:U24>WQF', 'input:U14>IODTKN', DTACK, 'LAG_IN'], 'U24 は WQF の 74S74（DR-214）'),
    ('input', 'r_port', ['@input:S2[AB]\\d', 'input:U9>D\\d+', 'LAG_IN'], ''),
    ('input', 'r_dtack', ['a:U201>ASN', 'a:U5>INPN', 'input:DEC>IODTKN', DTACK], ''),
    ('input', 'r_vpa', ['a:U201>ASN', 'a:U5>INPN', 'input:DEC>IOVPAN', 'a:U18>VPAN'], ''),
    ('input', 'w_wsn', ['input:DEC>WSN'], 'IRQ の CLK8 の遅れは余裕を増やすが数えない'),
    ('input', 'seq_as', AS_B, ''),
    # ---- Staging RAM・文字 ROM の部（staging。A 基板）
    ('staging', 'fab_write_wr', ['a:U61', 'a:U65>WE[LU]N', '-@a:RA\\d+'],
     HOLD + '。番地の道（STC の tCO、74S158）の最小の遅れ（資料にない）に頼る保持で、v1 は回路を変えず、'
     '作った基板で測る [V]（DR-217）'),
    ('staging', 'crom_cpu', ['@a:LA\\d+', '@a:ROM_A\\d+'], ''),
    ('staging', 'fab_read_hold', [], HOLD),
    ('staging', 'bct_setup', ['a:BCT>F[01]|XWN'], ''),
    ('staging', 'fab_write_dh', ['a:U61', 'a:U65>WE[LU]N'], ''),
    ('staging', 'fab_write_wp', ['a:STC>FW[UL]N'], ''),
    ('staging', 'half_setup', ['a:STC>FW[UL]N|LE2', '-a:U63>C16N'], ''),
    ('staging', 'sd_gap', [], HOLD),
    ('staging', 'dtack', ['a:CRA>CRA_DTKN', 'a:BCT>DTKN', 'a:U65>SDTKN', DTACK], ''),
    ('staging', 'cpu_read', ['@a:RA\\d+', '@a:P\\d', '@a:SD\\d+', 'a:U51>D\\d+'], ''),
    ('staging', 'crom_release', ['@a:ROM_A\\d+'], ''),
    ('staging', 'cpu_addr', ['@a:LA\\d+', '@a:RA\\d+', '@a:P\\d', '@a:SD\\d+', 'a:U51>D\\d+'], ''),
    ('staging', 'fab_read_out', ['a:U53>FD\\d+', 'b:U45>FD\\d+', '-b:TIM>SCLK'], ''),
    ('staging', 'rq_setup', ['b:U150>RQ[09]N'], ''),
    ('staging', 'fab_write_dw', ['b:U46>AFD\\d+', '@a:SD\\d+'], ''),
    ('staging', 'as_setup', ['a:U201>ASN'], ''),
    ('staging', 'fab_read_latch', ['@a:PA\\d+', '@a:SD\\d+'], ''),
    ('staging', 'crom_hold', [], HOLD),
    ('staging', 'cpu_write_wr', [], HOLD),
    # ---- 映像の部（video。A 基板）
    ('video', 'b_cs_wdata', ['a:U85>ACSN'], ''),
    ('video', 'b_cs_rw', ['a:U201>RW', 'a:U86>ACRW'], ''),
    ('video', 'b_cs_half', ['a:ABR>CQN', '-a:U63>C16N'], ''),
    ('video', 'v_write', ['a:U204>MAD\\d+', '-a:U101>CASN'], ''),
    ('video', 'b_dts', ['a:U93>DTS'], ''),
    ('video', 'v_col', ['a:VTM>COEN', 'a:U106>DA\\d', '-a:U101>CASN'], ''),
    ('video', 'b_dts_sync', [], '1 段目は 74LS175 の中の線（0.3 ns 未満）'),
    ('video', 'v_read', ['a:U101>U_VID_RASN|CASN', 'a:U109>MAD\\d+'], ''),
    ('video', 'v_row_hold', ['a:U101>U_VID_RASN'], ''),
    ('video', 'v_rsh', ['a:U101>CASN'], ''),
    ('video', 'b_dkf', [], ''),
    ('video', 'b_cs_hold', ['a:U85>ACSN'], ''),
    ('video', 'v_read_hold', [], HOLD),
    # ---- 映像の出力の部（output。A 基板）
    ('output', 'p_rd_dtack', ['a:U201>ASN', 'a:U5>VWINN', 'a:VDC>IODTKN', DTACK], ''),
    ('output', 'p_wf_width', [], HOLD),
    ('output', 'p_crco', ['a:U144>CRCO'], ''),
    ('output', 'p_cmp', ['a:VDC>CMPCKN|RWSN'], ''),
    ('output', 'p_rw', ['a:U201>RW'], ''),
    ('output', 'o_as', ['a:U97>ASVB', 'a:U105>AV', '-a:U105>DCK'], ''),
    ('output', 'p_as', ['a:U201>ASN'], ''),
    ('output', 'p_tk', [], ''),
    ('output', 'p_hs1', ['@a:U_VID_HS1'], ''),
    ('output', 'o_latch_hold', [], HOLD),
    # ---- CPU・メモリ部（hostbus.md §09 の表。t_div 9 で数えた余裕）
    ('hostbus', 'addr_drc', 58.5, ['T_DIV', '@a:A\\d+'], '番地 → ADEC0 → DRC（at＋2 の 16 MHz の縁）'),
    ('hostbus', 'as_drc', 31.0, ['T_DIV', 'a:U201>ASN'], 'AS → DRC（at＋2 の縁）'),
    ('hostbus', 'dtkn', 12.5, ['a:BCT>DTKN', 'a:U65>SDTKN', DTACK], 'BCT の DTKN → 74S11 → 74S11 → 68000'),
    ('hostbus', 'rascn_dtack', 20.0, ['a:DRC>RASCN', DTACK], 'DRC の RASCN → 74S11 → 68000（＋t_div は数えない）'),
    # Main RAM の 3 行は MB8264A-10（tRAC 100、tCAC 50、tRAH 10。DR-216 の前は HM4864A-12 で 30.0・20.5・7.5）
    ('hostbus', 'ram_ras', 50.0, ['a:DRC>RASCN', 'a:U18>U_HB_RASN', 'a:U28'],
     'Main RAM の読出し（RAS から。＋t_div は数えない。DRAM は D3 の MB8264A-10）'),
    ('hostbus', 'ram_cas', 30.5, ['a:DRC>RASCN', 'a:U19>CAS[LU]N', 'a:U28'],
     'Main RAM の読出し（CAS から。＋t_div は数えない。DRAM は D3 の MB8264A-10）'),
    ('hostbus', 'ram_trah', 12.5, ['a:U18>U_HB_RASN', '-@a:MA\\d'], 'Main RAM の行の保持（tRAH 10）'),
    ('hostbus', 'ram_tasc', 22.0, ['@a:MA\\d', '-a:U19>CAS[LU]N'], 'Main RAM の列のセットアップ（tASC 0）'),
    ('hostbus', 'berr', 27.5, ['a:BCT>BERRN'], 'BCT の BERRN → 68000（tASI）'),
    ('hostbus', 'drc_rfs', 22.5, ['a:DRC', 'a:RFS'], 'DRC・RFS の間（16 MHz）'),
    ('hostbus', 'rfbn', 29.5, ['a:RFS>RFBN', '@a:MA\\d'], 'RFBN → 74S153 → 最初のリフレッシュの RAS'),
    ('hostbus', 'wd_rco', 7.5, ['@a:U_HB_RCO\\d'], '見張り：RCO → ENP・ENT'),
    ('hostbus', 'wd_drc', 10.5, ['a:U11', 'a:U12'], '見張り：WD7・WD10 → DRC'),
    ('hostbus', 'wcln', 27.5, ['a:DRC>WCLN'], '見張り：WCLN → 74LS163 の CLR'),
    ('hostbus', 'clk8b', 19.5, ['T_DIV', 'LAG_B'],
     'CLK8B（C16＋t_div＋74S244 9）→ C16 で数える PAL の CLK8 の入力（次の縁、tSU 25）。37.5−9−9＝19.5'),
    # ---- Data Fabric（fabric.md §03 の表）
    ('fabric', 'arm_seq', 10.0, ['b:STS', 'b:CST', 'b:ELG'], 'トリガの許可 → 頭の判断（STS → ARMX → CST → ELG → SEQ）'),
    ('fabric', 'q3_abt', 15.5, ['b:TIM>WPHN', 'b:U68>ABQN'], 'q3 の印 → 打切り（WPHN → 74S32 → P1A・P2A）'),
    ('fabric', 'port2', 22.5, ['b:P1A'], 'アクセスの始まり → port 2'),
    ('fabric', 'kil', 25.0, ['b:P1A', 'b:P2A', 'b:OPB', 'b:EVT'], 'ポートの答え → 状態'),
    # A ファイルの 3 行は 74S189A（tAA 25。DR-215 の前は 74S189 の 35 で、28.0・3.0・3.5）
    ('fabric', 'abus_cy', 38.0, ['@b:ABUS\\d+', 'b:U67>CY'], 'A バス → 桁上げ → 状態'),
    ('fabric', 'cy_blk', 13.0, ['@b:ABUS\\d+', 'b:U67>CY', 'b:EVT'], '桁上げ → ブロックの終わり → 状態'),
    ('fabric', 'a_sum', 13.5, ['@b:ABUS\\d+'], 'A ファイル → 和のラッチ（74S283 の線は 0.3 ns 未満）'),
    ('fabric', 'b_sum', 3.0, ['b:AFC1'], 'B ファイル → 和のラッチ（74LS670・74S283 の線は 0.3 ns 未満）'),
    ('fabric', 'nx', 10.0, ['b:CST', 'b:U70>USEL', 'b:U32'], '候補の段階 → NX'),
    ('fabric', 'nx_lg', 7.5, ['b:U32', 'b:U44>LG_X', 'b:U70>LG_N', 'b:U42>LG'], '候補の段階 → LG → NX'),
    ('fabric', 'nx_arm', 10.0, ['b:STS', 'b:CST', 'b:ELG', 'b:U70'], 'トリガの許可 → NX の有効'),
    ('fabric', 'hold', 25.0, ['b:CST', 'b:U42', 'b:U41>HOLD'], '段階 → HOLD → 頭の判断'),
    ('fabric', 'cpu_y', 6.0, ['T_DIV', 'a:U201>[UL]DSN', 'a:U79>B[UL]DSN', 'b:HDEC0'],
     'CPU のストローブ → Y（15−t_div。OI-092 の (1)）'),
    ('fabric', 'cap_req', 27.5, ['b:HACK'], '取込みの印 → 要求'),
    ('fabric', 'cpu_bfile', 3.0, ['T_DIV15', 'a:U79>B[UL]DSN', 'b:HDEC0', 'b:HDEC1'],
     'CPU の B ファイルの書込み → 和のラッチ（t_div を 15 で数えた）'),
    ('fabric', 'cpu_req', 25.0, ['b:REQ', 'b:CST', 'b:ELG'], 'CPU の要求 → 頭の判断'),
    ('fabric', 'stop_abt', 28.0, ['b:REQ', 'b:OPA', 'b:U68>ABQN'], 'STOP の要求 → 打切り'),
]


class Net:
    """結線表と盤から、部品の出力ごとの遅れの増しを引く。"""

    def __init__(self):
        self.s = review.System()
        lens = review.trace_lengths(self.s)
        self.out = {}         # (b, ref) → [(ピンの名前, 系のネット, 遅れの増し, 立上り, 容量)]
        self.drv = {}         # 系のネット → [(b, ref, 遅れの増し, 立上り, 容量)]
        for i in range(len(self.s.nets)):
            if self.s.is_power(i):
                continue
            r = review.analyse(self.s, i)
            total = r['cap'] + review.PF_PER_MM * lens.get(i, 0)
            up = sum(1 / rv for _, _, rv in r['pull_up'])
            for b, ref, n, q, pp in r['pins']:
                if q.etype not in review.DRIVE or pp.get('iol', 0) <= 0:
                    continue
                c = total - pp.get('cin', 0)
                dt = review.extra_delay(pp, c)
                rise = review.RISE_K * c / up * 1e-3 if up and q.etype in ('open_collector', 'open_emitter') else None
                self.out.setdefault((b, ref), []).append((q.name, i, dt, rise, c))
                self.drv.setdefault(i, []).append((b, ref, dt, rise, c))
        self.pal = {}         # (b, PAL の名前) → 記号
        for b in self.s.boards:
            with open(HERE / 'boards' / f'{b}.toml', 'rb') as f:
                t = tomllib.load(f)
            for v in t.get('hdl', {}).get('parts', {}).values():
                if isinstance(v, dict) and 'pal' in v:
                    self.pal[(b, v['pal'].split(':')[-1])] = v['ref']

    def ref(self, b, name):
        if re.fullmatch(r'[A-Z]+\d+', name) and (b, name) in self.out or (b, name) in self.s.rows:
            return name
        if (b, name) in self.pal:
            return self.pal[(b, name)]
        raise KeyError(f'{b}:{name} がない')

    def names(self, i):
        return [name for _, name in self.s.nets[i]]

    def delay(self, spec):
        """駆動の指定 → (遅れの増し ns, 説明)。合うネットや出力がなければ KeyError。"""
        sign, kind, body = 1, 'dt', spec
        if body.startswith('-'):
            sign, body = 0, body[1:]
        if body.startswith('rise:'):
            kind, body = 'rise', body[5:]
        cands = []            # (b, ref, 系のネット, 遅れの増し, 立上り, 容量)
        if body.startswith('@'):
            b, pat = body[1:].split(':', 1)
            hits = {i for i, nets in enumerate(self.s.nets) for bb, nm in nets if bb == b and re.fullmatch(pat, nm)}
            if not hits:
                raise KeyError(f'{spec}：合うネットがない')
            cands = [(bb, ref, i, dt, rise, c) for i in hits for bb, ref, dt, rise, c in self.drv.get(i, [])]
        else:
            part, _, pat = body.partition('>')
            b, name = part.split(':', 1)
            ref = self.ref(b, name)
            cands = [(b, ref, i, dt, rise, c) for pin, i, dt, rise, c in self.out.get((b, ref), [])
                     if not pat or any(re.fullmatch(pat, nm) for nm in self.names(i))]
            if not cands:
                raise KeyError(f'{spec}：合う出力がない')
        best = None
        for bb, ref, i, dt, rise, c in cands:
            v = rise if kind == 'rise' else dt
            if v is None:
                continue
            if best is None or v > best[0]:
                best = (v, f'{bb}:{ref}（{self.s.part(bb, ref)["value"]}）→ {self.s.label(i)} {c:.0f} pF')
        if best is None:
            return 0.0, f'{spec}：値なし'
        return sign * best[0], best[1]

    def has(self, spec):
        try:
            self.delay(spec)
            return True
        except KeyError:
            return False


def load_block(name):
    p = ROOT / BLOCKS[name]
    sys.path.insert(0, str(p.parent))
    spec = importlib.util.spec_from_file_location(f'_lt_{name}', p)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def block_rows(m, tdiv_add):
    """道具の budget() を、T_DIV を足して回す。{記号: (前の余裕, 後の余裕, 経路)}。"""
    before = {r[0]: (r[2] - r[3], r[1]) for r in m.budget()}
    times = getattr(m, 'TIMES', None)
    after = before
    if times is not None and 'T_DIV' in times:
        old = times['T_DIV']
        times['T_DIV'] = old + tdiv_add
        try:
            after = {r[0]: (r[2] - r[3], r[1]) for r in m.budget()}
        finally:
            times['T_DIV'] = old
    return {k: (before[k][0], after[k][0], before[k][1]) for k in before}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--part', help='1 つの部品（基板:記号か PAL の名前）が駆動するネットと遅れの増し')
    ap.add_argument('--all', action='store_true', help='ROWS の行を全部出す（既定は余裕が 10 ns より小さいものと負）')
    a = ap.parse_args(argv)
    net = Net()
    if a.part:
        b, name = a.part.split(':', 1)
        ref = net.ref(b, name)
        for pin, i, dt, rise, c in net.out.get((b, ref), []):
            extra = f'、立上り {rise:.0f} ns' if rise is not None else ''
            print(f'{b}:{ref}.{pin} → {net.s.label(i)}：{c:.0f} pF、遅れの増し '
                  f'{"なし" if dt is None else f"{dt:.1f} ns"}{extra}')
        return 0
    tdiv, tdiv_s = net.delay(CLK8)
    cpu = net.s.sysof[('a', 'CLK8')]
    lag_in = 0.0 if net.s.sysof[('input', 'CLK8')] == cpu else max(0.0, net.delay(CLK8_IN)[0] - tdiv)
    lag_b = 0.0 if net.s.sysof[('b', 'CLK8')] == cpu else net.delay('@b:CLK8')[0]
    print(f'T_DIV の増し：{tdiv:.1f} ns（{tdiv_s}）。入力基板の CLK8 の遅れ（LAG_IN）：{lag_in:.1f} ns、'
          f'B の CLK8 の遅れの増し（LAG_B）：{lag_b:.1f} ns')
    tables = {}
    for name in BLOCKS:
        tables[name] = block_rows(load_block(name), tdiv)
    out, seen, errors = [], set(), []
    for row in ROWS:
        if len(row) == 4:
            blk, rid, specs, note = row
            if rid not in tables[blk]:
                errors.append(f'{blk}:{rid} が道具にない')
                continue
            m0, m1, path = tables[blk][rid]
        else:
            blk, rid, m0, specs, path = row
            note = ''
            m1 = m0
            if 'T_DIV' in specs:
                m1 = m0 - tdiv
            if 'T_DIV15' in specs:              # 表が t_div を 15 で数えた行
                m1 = m0 + 15.0 - (9.0 + tdiv)
        seen.add((blk, rid))
        terms = []
        for sp in specs:
            if sp in ('T_DIV', 'T_DIV15'):
                continue
            if sp == 'LAG_IN':
                terms.append((lag_in, '入力基板の CLK8 の遅れ'))
                continue
            if sp == 'LAG_B':
                terms.append((lag_b, 'B の CLK8 の遅れの増し'))
                continue
            try:
                terms.append(net.delay(sp))
            except KeyError as e:
                errors.append(f'{blk}:{rid}：{e.args[0]}')
        add = sum(v for v, _ in terms)
        out.append((m1 - add, blk, rid, m0, m1, add, terms, path, note))
    fail = bool(errors)
    for e in errors:
        print('誤り：', e)
    out.sort(key=lambda x: x[0])
    print(f'{"余裕":>6} {"前":>6} {"T_DIV":>6} {"増し":>5}  行')
    for mg, blk, rid, m0, m1, add, terms, path, note in out:
        if not a.all and mg >= 10:
            continue
        print(f'{mg:6.1f} {m0:6.1f} {m1:6.1f} {add:5.1f}  {blk}:{rid}  {path[:90]}')
        for v, desc in terms:
            print(f'{"":28}{v:5.1f}  {desc}')
        if note:
            print(f'{"":28}注：{note}')
        fail |= mg < 0
    missing = [(m1, blk, rid, path) for blk, rows in tables.items() for rid, (m0, m1, path) in rows.items()
               if m1 < LIMIT and (blk, rid) not in seen]
    print(f'ROWS {len(out)} 行。負 {sum(1 for x in out if x[0] < 0)}、10 ns 未満 {sum(1 for x in out if x[0] < 10)}')
    if missing:
        print(f'余裕が {LIMIT:.0f} ns より小さいのに ROWS にない道具の行：{len(missing)}')
        for m1, blk, rid, path in sorted(missing):
            print(f'  {m1:6.1f}  {blk}:{rid}  {path[:100]}')
    return 1 if fail or missing else 0


if __name__ == '__main__':
    sys.exit(main())
