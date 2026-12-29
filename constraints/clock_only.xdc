# Example based on the team's 30 ns timing target.
# Add the board-specific pinout, I/O standards, timing and reset requirements separately.
create_clock -name clk -period 30.000 [get_ports clk]
