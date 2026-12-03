# ports.jl -- serial port names, per platform.
#
# Linux resolves by /dev/serial/by-id, which is stable across reboots (the ttyUSBn
# numbers are not: they have shuffled between every session so far). Windows has
# COM numbers, assigned by the OS. Either can be overridden by an environment
# variable, for a rig wired differently: TIRF_PORT_561, TIRF_PORT_TLD, TIRF_PORT_KSC,
# TIRF_PORT_ND.
#
# Same idea as src/libraries.jl, which picks vendor library names the same way.

function _port(key, linux_byid, windows_com)
    env = get(ENV, "TIRF_PORT_" * uppercase(key), "")
    isempty(env) || return env
    return Sys.iswindows() ? windows_com : "/dev/serial/by-id/" * linux_byid
end

const PORT_561 = _port("561", "usb-FTDI_FT232R_USB_UART_A400f5Vw-if00-port0", "COM4")
const PORT_TLD = _port("tld", "usb-Thorlabs_APT_Laser_Diode_Controller_64838719-if00-port0", "COM5")
const PORT_KSC = _port("ksc", "usb-FTDI_FT232EX-if00-port0", "COM6")
const PORT_ND  = _port("nd",  "usb-FTDI_FT232R_USB_UART_A800d1Ol-if00-port0", "COM3")
