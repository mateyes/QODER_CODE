# =============================================================================
# ModelSim / QuestaSim 运行脚本（VHDL-2008）
#
# 在工程根目录（b3871119）执行：
#   vsim -c -do sim/run_modelsim.do      # 批处理模式，跑完自动退出
#   vsim -do sim/run_modelsim.do         # GUI 模式，跑完保留波形窗口
# =============================================================================

if {[file exists work]} {
    vdel -all
}
vlib work
vmap work work

vcom -2008 -work work rtl/axi_lite_master.vhd
vcom -2008 -work work sim/axi_lite_slave_model.vhd
vcom -2008 -work work sim/tb_axi_lite_master.vhd

vsim -voptargs=+acc work.tb_axi_lite_master

# GUI 模式的波形配置（批处理模式下不影响功能）
add wave -divider {控制与握手}
add wave /tb_axi_lite_master/clk /tb_axi_lite_master/resetn /tb_axi_lite_master/start
add wave /tb_axi_lite_master/busy /tb_axi_lite_master/done /tb_axi_lite_master/error
add wave -divider {写通道}
add wave /tb_axi_lite_master/awaddr /tb_axi_lite_master/awvalid /tb_axi_lite_master/awready
add wave /tb_axi_lite_master/wdata /tb_axi_lite_master/wvalid /tb_axi_lite_master/wready
add wave /tb_axi_lite_master/bresp /tb_axi_lite_master/bvalid /tb_axi_lite_master/bready
add wave -divider {读通道}
add wave /tb_axi_lite_master/araddr /tb_axi_lite_master/arvalid /tb_axi_lite_master/arready
add wave /tb_axi_lite_master/rdata /tb_axi_lite_master/rresp /tb_axi_lite_master/rvalid /tb_axi_lite_master/rready
add wave -divider {MDIO 模型}
add wave /tb_axi_lite_master/bfm_reg0500 /tb_axi_lite_master/bfm_reg0504 /tb_axi_lite_master/bfm_reg0508
add wave /tb_axi_lite_master/bfm_mdio_rdy /tb_axi_lite_master/bfm_mdio_rd
add wave -divider {结果}
add wave -radix hexadecimal /tb_axi_lite_master/mdio_reg_data

radix -hexadecimal
run -all

if {[batch_mode]} {
    quit -f
}
