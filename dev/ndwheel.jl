# ndwheel.jl -- Dynamixel AX-12 ND filter wheels on the ROBOTIS USB2Dynamixel
# (Protocol 1.0, 1 Mbps, FT232R A800d1Ol). One bus, three servos:
#   ID 3       561 wheel  (MIC_CoherentLaser561)
#   ID 1, ID 2 488 wheels (MIC_TIRFLaser488), in series
# AX-12: position 0-1023 = 0-300 deg.
using LibSerialPort

const ND_PORT = PORT_ND
const ND_BAUD = 1_000_000
const ND_ID   = 3                                       # default: the 561 wheel
const ND_TRANS   = [1, 0.51, 0.20, 0.09, 0.035, 0.0125] # 561 wheel, filter 1..6
const ND_ANGLE   = [300, 0, 60, 120, 180, 240]
const W488_TRANS = [1, 0.51, 0.28, 0.11, 0.065, 0.017]  # each 488 wheel, filter 1..6
const W488_ANGLE = [0, 60, 120, 180, 240, 300]
nd_angles(id) = id == ND_ID ? ND_ANGLE : W488_ANGLE
nd_units(deg) = round(Int, deg * 1023 / 300)
nd_deg(units) = units * 300 / 1023

nd_chk(b) = ~UInt8(sum(Int, b) & 0xff)
nd_packet(id, instr, params=UInt8[]) = (b = UInt8[id, length(params) + 2, instr, params...];
                                        UInt8[0xff, 0xff, b..., nd_chk(b)])

function nd_xfer(sp, id, pkt; timeout=0.3)
    bytesavailable(sp) > 0 && read(sp, bytesavailable(sp))
    write(sp, pkt)
    buf = UInt8[]; t0 = time()
    while time() - t0 < timeout
        n = bytesavailable(sp)
        n > 0 ? append!(buf, read(sp, n)) : sleep(0.005)
    end
    if length(buf) >= length(pkt) && buf[1:length(pkt)] == pkt
        buf = buf[length(pkt)+1:end]
    end
    i = findfirst(k -> k + 3 <= length(buf) && buf[k] == 0xff && buf[k+1] == 0xff && buf[k+2] == id,
                  1:length(buf))
    i === nothing && return nothing
    last = i + 3 + Int(buf[i+3])
    last <= length(buf) || return nothing
    nd_chk(buf[i+2:last-1]) == buf[last] || return nothing
    return (buf[i+4], buf[i+5:last-1])     # (error byte, params)
end

nd_open() = LibSerialPort.open(ND_PORT, ND_BAUD)

function nd_read(sp, addr, id=ND_ID)
    r = nd_xfer(sp, id, nd_packet(id, 0x02, UInt8[addr, 2]))
    (r === nothing || length(r[2]) < 2) && error("ND servo $id: no reply reading register $addr")
    return Int(r[2][1]) + 256 * Int(r[2][2])
end

function nd_write(sp, addr, val, id=ND_ID)
    r = nd_xfer(sp, id, nd_packet(id, 0x03, UInt8[addr, val & 0xff, (val >> 8) & 0xff]))
    r === nothing && error("ND servo $id: no reply writing register $addr")
    r[1] == 0 || error("ND servo $id: error byte $(r[1]) writing register $addr")
    nothing
end

nd_current(sp, id=ND_ID) = (p = nd_read(sp, 36, id); argmin(abs.(nd_angles(id) .- nd_deg(p))))

function nd_setfilter!(sp, k, id=ND_ID; timeout=3.0)
    a = nd_angles(id)
    1 <= k <= length(a) || error("ND filter must be 1-$(length(a))")
    target = nd_units(a[k])
    nd_write(sp, 30, target, id)                   # GOAL_POSITION
    t0 = time()
    while time() - t0 < timeout
        p = nd_read(sp, 36, id)                    # PRESENT_POSITION
        abs(p - target) <= 3 && return p
        sleep(0.05)
    end
    error("ND servo $id did not reach filter $k (target $target, at $(nd_read(sp, 36, id)))")
end
