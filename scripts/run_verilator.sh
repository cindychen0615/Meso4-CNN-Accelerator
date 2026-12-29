#!/usr/bin/env bash
# Run from any directory with Bash, GNU make, a C++20 compiler and Verilator 5.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
top=tb_meso4_top
obj=build/verilator
# Limit loop expansion in the reference model. Keep width diagnostics visible.
verilator --cc --timing --main --exe --unroll-count 16 --unroll-stmts 48 \
    -Wno-fatal --Mdir "$obj" --top-module "$top" rtl/*.v "tb/$top.v"
make -C "$obj" -f "V$top.mk" -j "${JOBS:-2}" CXXFLAGS=-std=c++20 CFG_CXXFLAGS_PCH_I=-include
"$obj/V$top" | tee build/sim.log
# The testbench uses $finish even on errors. Check the complete expected transcript.
sed -n '/^MESO4 CONV1 .* TEST START$/,/^ALL MESO4 .* TESTS PASSED!$/p' build/sim.log | tr -d '\r' > build/actual.txt
sed '/^ALL MESO4 .* TESTS PASSED!/q' tb/meso4_expected.txt | tr -d '\r' > build/expected.txt
diff -u build/expected.txt build/actual.txt
grep -Fxq 'Total errors = 0' build/actual.txt
grep -Fxq 'ALL MESO4 CONV1 CONV2 CONV3 CONV4 FC1 FC2 TESTS PASSED!' build/actual.txt
echo 'PASS - full testbench output matched tb/meso4_expected.txt through the PASS line.'
