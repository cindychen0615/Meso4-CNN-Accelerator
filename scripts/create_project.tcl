# Start Vivado with no project open. From this repository's root, run
# source scripts/create_project.tcl
set root [file normalize [file join [file dirname [info script]] ..]]
set dest [file join $root build vivado]
set part xc7a200tfbg676-1
set sources [lsort [glob -directory [file join $root rtl] *.v]]
set tb [file join $root tb tb_meso4_top.v]
set clock_xdc [file join $root constraints clock_only.xdc]
if {[llength $sources] == 0 || ![file isfile $tb] || ![file isfile $clock_xdc]} {
    error "Missing RTL, testbench or example clock file. Check the extracted repository."
}
if {[file exists [file join $dest meso4.xpr]]} {
    error "A project already exists at $dest/meso4.xpr. Open it or select a new build directory."
}
file mkdir $dest
create_project meso4 $dest -part $part
set_property target_language Verilog [current_project]
add_files -fileset sources_1 -norecurse $sources
add_files -fileset sim_1 -norecurse $tb
add_files -fileset constrs_1 -norecurse $clock_xdc
set_property top meso4_top [get_filesets sources_1]
set_property top tb_meso4_top [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Project created in $dest. Start behavioral simulation, then use run all."
