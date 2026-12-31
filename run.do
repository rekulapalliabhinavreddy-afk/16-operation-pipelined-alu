# ModelSim / QuestaSim. From this directory:
#   vsim -c -do "do run.do; quit -f"     (batch)
#   vsim -do run.do                      (GUI)
if {[file exists work]} { vdel -lib work -all }
vlib work
vlog ../rtl/*.v
vlog -sv ../tb/tb_pipelined_alu.sv
vsim -voptargs=+acc -onfinish stop work.tb_pipelined_alu
if {[catch {batch_mode} is_batch]} { set is_batch 0 }
if {!$is_batch} { add wave -r sim:/tb_pipelined_alu/dut/* }
run -all
