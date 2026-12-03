# tld.jl -- 642 TLD001 laser diode driver over APT serial (ttyUSB1): shared helpers.
# Writes used: LA_SET_PARAMS sub 1 (setpoint). Sub 0D (W/A, POLARITY) is NEVER written.
# Power mode, as MATLAB MIC_TIRF.m: setpoint = mW / 182.5 W/A / 1 mA TIA * 32767, max 80 mW.
using LibSerialPort
const TLD_PORT  = PORT_TLD
const TLD_DEST  = 0x50; const TLD_SRC = 0x01
const TLD_WPERA = 182.5; const TLD_TIA_MA = 1.0; const TLD_MAXMW = 80.0
tld_raw(mw)  = round(Int, clamp(mw, 0.0, TLD_MAXMW) / TLD_WPERA / TLD_TIA_MA * 32767)
tld_mw(raw)  = raw / 32767 * TLD_TIA_MA * TLD_WPERA

function open_tld()
    sp = LibSerialPort.open(TLD_PORT, 115200)
    try
        LibSerialPort.Lib.sp_set_flowcontrol(sp.ref, LibSerialPort.Lib.SP_FLOWCONTROL_RTSCTS)
    catch e
        @warn "642: no RTS/CTS flow control" exception=e
    end
    sp
end

function tld_request(sp, bytes; timeout=0.5)
    bytesavailable(sp) > 0 && read(sp, bytesavailable(sp))
    write(sp, UInt8.(bytes))
    buf = UInt8[]; t0 = time()
    while time() - t0 < timeout
        n = bytesavailable(sp)
        n > 0 ? append!(buf, read(sp, n)) : sleep(0.01)
    end
    buf
end

function tld_messages(buf)
    out = []; i = 1
    while i + 5 <= length(buf)
        id = Int(buf[i]) | Int(buf[i+1]) << 8
        if buf[i+4] & 0x80 != 0
            len = Int(buf[i+2]) | Int(buf[i+3]) << 8
            i + 5 + len <= length(buf) || break
            push!(out, (id, buf[i:i+5], buf[i+6:i+5+len])); i += 6 + len
        else
            push!(out, (id, buf[i:i+5], UInt8[])); i += 6
        end
    end
    out
end

tld_u16(d, k) = Int(d[k]) | Int(d[k+1]) << 8
tld_i16(d, k) = (v = tld_u16(d, k); v >= 32768 ? v - 65536 : v)
tld_u32(d, k) = UInt32(d[k]) | UInt32(d[k+1]) << 8 | UInt32(d[k+2]) << 16 | UInt32(d[k+3]) << 24

function tld_req(sp, sub)              # LA_REQ_PARAMS 0x0801 -> data of the matching GET 0x0802
    buf = tld_request(sp, [0x01, 0x08, sub, 0x00, TLD_DEST, TLD_SRC])
    for (id, h, d) in tld_messages(buf)
        id == 0x0802 && length(d) >= 2 && tld_u16(d, 1) == sub && return d
    end
    error("642: no reply to request sub $(string(sub, base=16))")
end

tld_status(sp) = tld_u32(tld_req(sp, 0x07), 3)

function tld_setpoint!(sp, mw)         # LA_SET_PARAMS sub 1, then verify by read-back
    raw = tld_raw(mw)
    tld_request(sp, [0x00, 0x08, 0x04, 0x00, TLD_DEST | 0x80, TLD_SRC,
                     0x01, 0x00, raw & 0xff, (raw >> 8) & 0xff]; timeout=0.2)
    got = tld_u16(tld_req(sp, 0x01), 3)
    got == raw || error("642: setpoint read-back $got, expected $raw")
    raw
end
