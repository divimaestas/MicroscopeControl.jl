# rig_642.jl -- 642 TCube TLD001 for rig_lights.jl (APT serial, ttyUSB1), after MIC_TCubeLaserDiode.m:
# closed loop (power) mode, W/A 182.5, TIA 1 mA, max 80 mW (MIC_TIRF.m). mW = laser output (photodiode).
# The TLD001 only accepts a setpoint while its output is ENABLED (verified 2026-10-21; it is
# why MATLAB re-sends power in on()). So `642 power` while off is remembered and sent at `642 on`.
# Needs the TLD001 key ON. Sub 0D (W/A, polarity) is never written.
include(joinpath(@__DIR__, "tld.jl"))
LS[:tld_on] = false; LS[:tld_mw] = 1.0

hastld() = haskey(LT, :tld)
tld_send(b) = tld_request(LT[:tld], b; timeout=0.2)
function tld_write_sp(mw)
    raw = tld_raw(mw)
    tld_send([0x00, 0x08, 0x04, 0x00, TLD_DEST | 0x80, TLD_SRC, 0x01, 0x00, raw & 0xff, (raw >> 8) & 0xff])
end

function tld_init!()
    try
        sp = open_tld()
        try
            tld_status(sp)
            LT[:tld] = sp
        catch e
            close(sp); rethrow()
        end
    catch e
        println("642: not available (", e isa ErrorException ? e.msg : e, ")")
    end
end

function tld_safe!()
    hastld() || return
    try tld_write_sp(0.0) catch; end
    try tld_send([0x12, 0x08, 0x00, 0x00, TLD_DEST, TLD_SRC]) catch e; println("  642 disable failed: ", e) end
    LS[:tld_on] = false
end

function tld_close!()
    hastld() || return
    try close(LT[:tld]) catch; end
    nothing
end

tld_status_line() = println("  642          $(hastld() ? onoff(LS[:tld_on]) : "n/a")  set $(round(LS[:tld_mw], digits=2)) mW (laser output)")

function cmd642(parts)
    hastld() || error("642 not available (see the startup message)")
    sp = LT[:tld]
    sub = lowercase(parts[2])
    if sub == "on"
        tld_status(sp) & 0x2 == 0x2 || error("TLD001 key is OFF -- turn the key on first")
        tld_send([0x14, 0x08, 0x00, 0x00, TLD_DEST, TLD_SRC])   # closed loop (power mode)
        tld_send([0x11, 0x08, 0x00, 0x00, TLD_DEST, TLD_SRC])   # enable output
        tld_write_sp(LS[:tld_mw])                               # setpoint only takes while enabled
        LS[:tld_on] = true
    elseif sub == "off"
        tld_write_sp(0.0)
        tld_send([0x12, 0x08, 0x00, 0x00, TLD_DEST, TLD_SRC])   # disable output
        LS[:tld_on] = false
    elseif sub == "power"
        req = parse(Float64, parts[3])
        mw = clamp(req, 0.0, TLD_MAXMW)
        mw != req && println("  clamped $req -> $mw mW (range 0-$TLD_MAXMW)")
        LS[:tld_mw] = mw
        LS[:tld_on] ? tld_write_sp(mw) : println("  642 is off: $mw mW will be applied at 642 on")
    elseif sub == "status"
        sp1 = tld_u16(tld_req(sp, 0x01), 3); d = tld_req(sp, 0x04); st = tld_status(sp)
        println("  setpoint read-back $sp1 (= $(round(tld_mw(sp1), digits=2)) mW)")
        println("  current $(round(tld_i16(d,3)*200/32768, digits=2)) mA   PD power $(round(tld_mw(tld_u16(d,5)), digits=2)) mW   voltage $(round(tld_i16(d,7)/1000, digits=3)) V")
        println("  status 0x$(string(st, base=16, pad=8))   output $(st & 0x1 == 0x1 ? "ON" : "off")   key $(st & 0x2 == 0x2 ? "on" : "OFF")")
        return true
    else
        error("642 on|off|power <mW>|status")
    end
    lights_status(); return true
end
