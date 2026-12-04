# =============================================================================
# Vivado xsim 运行脚本（VHDL-2008）
#
# 在工程根目录（b3871119）、Vivado 命令环境中依次执行：
#   xvhdl -2008 rtl/axi_lite_master.vhd
#   xvhdl -2008 sim/axi_lite_slave_model.vhd
#   xvhdl -2008 sim/tb_axi_lite_master.vhd
#   xelab -debug typical -s tb_sim tb_axi_lite_master
#   xsim tb_sim -tclbatch sim/run_xsim.tcl      # 批处理模式
#
# GUI 模式（先执行 xelab，再手动观察波形）：
#   xsim tb_sim -gui
# =============================================================================

# 可选：GUI 模式下记录全部波形
# log_wave -recursive *

run all
quit
