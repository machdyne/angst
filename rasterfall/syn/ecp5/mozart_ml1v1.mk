# Machdyne Mozart ML1 v1 (LFE5U-45F, CABGA256), the earlier ML1 without LED.
# Pins from the PCB: machdyne/sechzig pcb/ml1_v1/ml1.kicad_pcb.
DEVICE     = 45k
PACKAGE    = CABGA256
LPF        = syn/ecp5/mozart_ml1v1.lpf
CLK_HZ     = 48000000
DIV        = 22
NPIN       = 1
NLED       = 1
LED_INV    = 0
EXTRA_DEFS = -DRF_NOPINS -DRF_NOLED -DRF_PROGRAMN
