# =============================================================================
# Vivado xsim run script (VHDL-2008)
#
# Run from the project root (b3871119) in a Vivado command shell:
#   xvhdl -2008 rtl/axi_lite_master.vhd
#   xvhdl -2008 sim/axi_lite_slave_model.vhd
#   xvhdl -2008 sim/tb_axi_lite_master.vhd
#   xelab -debug typical -s tb_sim tb_axi_lite_master
#   xsim tb_sim -tclbatch sim/run_xsim.tcl      # batch mode
#
# GUI mode (run xelab first, then observe waveforms manually):
#   xsim tb_sim -gui
# =============================================================================

# Optional: log all waveforms in GUI mode
# log_wave -recursive *

run all
quit
