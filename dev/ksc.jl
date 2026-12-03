# ksc.jl -- KSC101 K-Cube solenoid controller (561 shutter), read-only over APT serial.
#
# The 561 shutter is an SH05 on a KSC101, driven by a TTL on Dev1/port1/line1
# (PFI1 -> BNC-2110 USER 2 -> KSC101 TRIG 1). That path works and is the one the
# rig uses; see rig_lights.jl. Nothing here drives the blade.
#
# What this file is for: the cube's digital display is dead, so its operating mode
# and -- more importantly -- whether it is PRIMED cannot be read from the front
# panel. An unprimed cube accepts the TTL and does nothing, which is indistinguishable
# from a broken DAQ line. These helpers read the cube over USB so startup can say
# what state it is in.
#
# PRIMING. In Triggered mode the cube responds to TRIG 1 only after the top panel
# WHEEL HAS BEEN MOVED UP. Priming is a physical act, is lost when the unit is
# powered down, and cannot be set or read over serial. If the 561 shutter does not
# respond, move the wheel up before suspecting anything else.
#
# The cube enumerates as a GENERIC FTDI device ("FT232EX", 0403:6015, SerialNumber=0),
# not under a Thorlabs name. This is why /dev/serial/by-id, Kinesis and Windows PnP
# were all read as showing no K-Cube. The by-id path below is therefore not unique to
# this cube; if a second FT232EX is ever attached, match on the model string instead.
#
# Operating mode must be 4 (Triggered) for the TTL path. Manual mode is for the top
# panel wheel and ignores TRIG 1 -- do not set it while the rig expects the DAQ line.
#
# Protocol: APT Communications Protocol, solenoid messages.
#   MGMSG_MOT_SET_SOL_OPERATINGMODE 0x04C0 / REQ 0x04C1 / GET 0x04C2
#       1 Manual, 2 Single, 3 Auto, 4 Triggered
#   MGMSG_MOT_REQ_SOL_STATE 0x04CC / GET 0x04CD
# NB the state register does NOT track the blade while the cube is under trigger
# control: it reads 0 with the shutter held open by the TTL. Do not use it as a
# shutter state source. LS[:sh561] is authoritative.

const KSC_PORT = PORT_KSC
const KSC_DEST = 0x50; const KSC_SRC = 0x01
const KSC_CHAN = 0x01
const KSC_TRIGGERED = 0x04
ksc_modename(m) = m == 0x01 ? "Manual" : m == 0x02 ? "Single" :
                  m == 0x03 ? "Auto"   : m == 0x04 ? "Triggered" : "mode $m"

# This cube answers at 115200 regardless of RTS/DTR; it is silent at 9600.
open_ksc() = LibSerialPort.open(KSC_PORT, 115200)

function ksc_request(sp, bytes; timeout=0.5)
    bytesavailable(sp) > 0 && read(sp, bytesavailable(sp))
    write(sp, UInt8.(bytes))
    buf = UInt8[]; t0 = time()
    while time() - t0 < timeout
        n = bytesavailable(sp)
        n > 0 ? append!(buf, read(sp, n)) : sleep(0.01)
    end
    buf
end

function ksc_get(sp, reqid, getid)              # short form: id(2) chan 00 dest src
    buf = ksc_request(sp, [reqid & 0xff, (reqid >> 8) & 0xff, KSC_CHAN, 0x00, KSC_DEST, KSC_SRC])
    for (id, h, _) in tld_messages(buf)
        id == getid && return h[4]
    end
    error("561 shutter: no reply to 0x$(string(reqid, base=16, pad=4))")
end

ksc_mode(sp) = ksc_get(sp, 0x04C1, 0x04C2)

# Read-only. Reports the mode; warns if it is not Triggered, but does not change it.
function ksc_check!()
    try
        sp = open_ksc()
        try
            m = ksc_mode(sp)
            if m == KSC_TRIGGERED
                println("561 shutter  KSC101 in Triggered mode (TTL on P1/L1); prime with the top panel wheel UP")
            else
                println("561 shutter  KSC101 is in $(ksc_modename(m)) -- the TTL on P1/L1 will be ignored until it is Triggered")
            end
        finally
            close(sp)
        end
    catch e
        println("561 shutter  KSC101 not reachable over USB (", e isa ErrorException ? e.msg : e,
                ") -- TTL path unaffected, mode cannot be verified")
    end
end
