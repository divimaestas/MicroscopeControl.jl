# rig_lights.jl -- light control shared by rig_session.jl and tirf_srcollect.jl
# Wiring from MIC_TIRF.m and the MATLAB laser classes:
#   405 CrystaLaser : ao1 = power, port0/line3 = TTL on/off (this IS emission)
#   IX71 lamp       : ao3 = level, port0/line12 = on/off
#   488 shutter     : port0/line4 (MIC_ShutterTTL)
#   561 Sapphire    : serial L=/P= (CoherentSapphireControl)
#                     shutter port1/line1 = PFI1 -> USER 2 -> KSC101 K-Cube TRIG 1
#                     ND wheel = Dynamixel AX-12 ID 3 on the USB2Dynamixel (ndwheel.jl)
# All outputs go OFF/closed at start, on `off`, and on exit.
# The ND wheel is only moved on request (561 power / 561 nd), never at start or exit.
using MicroscopeControl.HardwareImplementations.NIDAQcard
include(joinpath(@__DIR__, "ports.jl"))      # serial port names, per platform
include(joinpath(@__DIR__, "ndwheel.jl"))
const CS  = MicroscopeControl.HardwareImplementations.CoherentSapphireControl
const LSI = MicroscopeControl.HardwareInterfaces.LightSourceInterface

const L405_MIN = 0.25   # mW, measured 2017 (MATLAB class)
const L405_MAX = 8.5
l405_volts(mw) = 5 * mw / (L405_MAX - L405_MIN)   # MATLAB's mapping, kept for parity
const LAMP_VMAX = 5.0
const S561_PORT = PORT_561
const S561_LMIN  = 10.0    # Sapphire setpoint limits, mW at the laser
const S561_LMAX  = 110.0
const S561_NDMAX = 100.0   # MATLAB keeps the laser <= 100 mW when it picks a filter

const LT = Dict{Symbol,Any}()
const LS = Dict{Symbol,Any}(:l405_on => false, :l405_mw => L405_MIN,
                            :lamp_on => false, :lamp_v => 1.0, :sh488 => false,
                            :s561_on => false, :s561_laser => S561_LMIN, :sh561 => false,
                            :nd => 0)

# MATLAB's Low/High presets (MIC_TIRF_SRcollect.m lines 136-143) and focus flags.
# Setting a preset only stores it; `focus low` / `focus high` apply them, as in
# focusLow()/focusHigh(): flagged lights get their preset and go on, the rest go off.
const PRESETS = Dict{Symbol,Float64}(
    :p405_low => 1.0, :p405_high => 4.0,
    :p488_low => 1.0, :p488_high => 10.0,
    :p561_low => 1.0, :p561_high => 10.0,
    :p642_low => 1.0, :p642_high => 80.0)
const FOCUS = Dict{String,Bool}("405" => false, "488" => false,
                                "561" => false, "642" => false, "lamp" => false)
# MATLAB's Laser<n>Aq flags: which lights are on during an acquisition run
# (MIC_TIRF_SRcollect.m ~line 398). Stored here; used by the acquisition code.
const ACQ = Dict{String,Bool}("405" => false, "488" => false,
                              "561" => false, "642" => false, "lamp" => false)

out!(k, v) = setvoltage(LT[:daq], LT[k], Float64(v))
# The shutters are ShutterTTL devices; LS keeps the panel's copy of their state.
sh!(k, open::Bool) = (open ? open_shutter(LT[k]) : close_shutter(LT[k]); LS[k] = open; nothing)
has561() = haskey(LT, :s561)
hasnd()  = haskey(LT, :nd)
s561_eff() = LS[:nd] > 0 ? LS[:s561_laser] * ND_TRANS[LS[:nd]] : NaN

function lights_init!()
    d = NIdaq()
    LT[:daq]    = d
    LT[:l405ao] = createtask(d, "AO", "Dev1/ao1")
    LT[:l405tt] = createtask(d, "DO", "Dev1/port0/line3")
    LT[:lampao] = createtask(d, "AO", "Dev1/ao3")
    LT[:lampdo] = createtask(d, "DO", "Dev1/port0/line12")
    LT[:sh488]  = ShutterTTL("Dev1/port0/line4"; unique_id="shutter488", daq=d)
    LT[:sh561]  = ShutterTTL("Dev1/port1/line1"; unique_id="shutter561", daq=d)
    try
        s = CS.CoherentSapphire(S561_PORT)
        MicroscopeControl.initialize(s)
        if s.connectionstatus
            LT[:s561] = s
            sp = tryparse(Float64, CS.query(s, "?SP"))
            sp === nothing || (LS[:s561_laser] = sp)
        else
            try MicroscopeControl.shutdown(s) catch; end
            println("561: no answer on serial (controller off or key off?) -- 561 commands disabled")
        end
    catch e
        println("561: could not open serial: ", e, " -- 561 commands disabled")
    end
    try
        p = nd_open()
        try
            LS[:nd] = nd_current(p); LT[:nd] = p
        catch e
            close(p); rethrow()
        end
    catch e
        println("ND wheel: not available (", e isa ErrorException ? e.msg : e, ") -- 561 power is at the laser only")
    end
    w488_init!()
    tld_init!()
    lights_safe!()
    println("lights  405 (ao1+P0/L3)  lamp (ao3+P0/L12)  488 shutter (P0/L4)  561 (serial + P1/L1",
            hasnd() ? " + ND wheel, filter $(LS[:nd])" : "", ")",
            has561() ? "" : " [561 serial unavailable]", ": all off/closed")
end

function lights_safe!()
    isempty(LT) && return
    sh!(:sh561, false); sh!(:sh488, false)
    tld_safe!()
    out!(:l405tt, 0); out!(:l405ao, 0)
    out!(:lampdo, 0); out!(:lampao, 0)
    if has561()
        try LSI.light_off(LT[:s561]) catch e; println("  561 L=0 failed: ", e) end
    end
    LS[:l405_on] = false; LS[:lamp_on] = false; LS[:sh488] = false
    LS[:s561_on] = false; LS[:sh561] = false
    nothing
end

function lights_close!()
    for k in (:sh488, :sh561)
        haskey(LT, k) && (try shutdown(LT[k]) catch; end; delete!(LT, k))
    end
    for k in (:l405ao, :l405tt, :lampao, :lampdo)
        if haskey(LT, k)
            try deletetask(LT[:daq], LT[k]) catch; end
        end
    end
    if has561()
        try MicroscopeControl.shutdown(LT[:s561]) catch; end
    end
    if hasnd()
        try close(LT[:nd]) catch; end
    end
    tld_close!()
    empty!(LT)
end

function apply405!()
    if LS[:l405_on]
        out!(:l405ao, l405_volts(LS[:l405_mw])); out!(:l405tt, 1)
    else
        out!(:l405tt, 0); out!(:l405ao, 0)
    end
end

function applylamp!()
    if LS[:lamp_on]
        out!(:lampao, LS[:lamp_v]); out!(:lampdo, 1)
    else
        out!(:lampdo, 0); out!(:lampao, 0)
    end
end

# MATLAB's rule: densest filter that keeps the laser between 10 and 100 mW.
function s561_plan(req)
    ks = [k for k in eachindex(ND_TRANS) if S561_LMIN <= req / ND_TRANS[k] <= S561_NDMAX]
    if !isempty(ks)
        k = ks[argmin(ND_TRANS[ks])]
        return k, req / ND_TRANS[k]
    end
    S561_LMIN <= req <= S561_LMAX && return 1, req
    error("561: $req mW is out of range ($(S561_LMIN * ND_TRANS[end])-$(S561_LMAX) mW after the ND wheel)")
end

function s561_setpower!(req)
    s = LT[:s561]
    if !hasnd()
        mw = round(clamp(req, S561_LMIN, S561_LMAX), digits=1)
        mw != req && println("  clamped $req -> $mw mW (laser range; ND wheel not available)")
        LSI.setpower(s, mw); LS[:s561_laser] = mw
        return
    end
    k, laser = s561_plan(req)
    laser = round(laser, digits=1)   # Sapphire stores 0.1 mW steps
    reopen = LS[:sh561]
    reopen && sh!(:sh561, false)                 # no flash while the wheel turns
    try
        if k != LS[:nd]
            nd_setfilter!(LT[:nd], k); LS[:nd] = k
        end
        LSI.setpower(s, laser); LS[:s561_laser] = laser
    finally
        reopen && sh!(:sh561, true)
    end
end

onoff(b) = b ? "ON" : "off"
oc(b) = b ? "OPEN" : "closed"

const QUIET = Ref(false)

function lights_status()
    QUIET[] && return
    mw = LS[:l405_mw]
    println("  405          $(onoff(LS[:l405_on]))  set $(round(mw,digits=2)) mW ($(round(l405_volts(mw),digits=3)) V)")
    nd = LS[:nd] > 0 ? "ND filter $(LS[:nd]) (T $(ND_TRANS[LS[:nd]])) -> ~$(round(s561_eff(), digits=3)) mW" : "ND n/a"
    println("  561          $(has561() ? onoff(LS[:s561_on]) : "n/a")  laser $(LS[:s561_laser]) mW  $nd  shutter $(oc(LS[:sh561]))")
    println("  lamp         $(onoff(LS[:lamp_on]))  level $(LS[:lamp_v]) V")
    w488_status()
    tld_status_line()
end

function presets_status()
    println("  focus flags: ", join([(FOCUS[w] ? "[$w]" : " $w ") for w in ("405","488","561","642","lamp")], " "))
    println("  acq flags:   ", join([(ACQ[w]   ? "[$w]" : " $w ") for w in ("405","488","561","642","lamp")], " "))
    for w in ("405","488","561","642")
        println("  $w   low $(PRESETS[Symbol("p",w,"_low")]) mW   high $(PRESETS[Symbol("p",w,"_high")]) mW")
    end
    println("  lamp  level $(LS[:lamp_v]) V")
end

function preset_command(w, parts)
    lvl = lowercase(parts[2])
    key = Symbol("p", w, "_", lvl)
    length(parts) >= 3 && (PRESETS[key] = parse(Float64, parts[3]))
    println("  $w $lvl preset = $(PRESETS[key]) mW")
    return true
end

function focus_apply(lvl)
    QUIET[] = true
    try
        for w in ("405", "488", "561", "642")
            try
                if w == "561" && !has561()
                    # Sapphire serial is down; skip it silently rather than printing per call.
                elseif FOCUS[w]
                    lights_command(w, [w, "power", string(PRESETS[Symbol("p",w,"_",lvl)])])
                    lights_command(w, [w, "on"])
                else
                    lights_command(w, [w, "off"])
                end
            catch e
                println("  $w skipped: ", e isa ErrorException ? e.msg : e)
            end
        end
        try
            FOCUS["lamp"] ? lights_command("lamp", ["lamp","on",string(LS[:lamp_v])]) :
                            lights_command("lamp", ["lamp","off"])
        catch e
            println("  lamp skipped: ", e isa ErrorException ? e.msg : e)
        end
    finally
        QUIET[] = false
    end
    println("  focus $lvl applied")
    lights_status()
    return true
end

function acq_command(parts)
    length(parts) >= 3 || error("acq 405|488|561|642|lamp on|off")
    sub = lowercase(parts[2])
    haskey(ACQ, sub) || error("acq 405|488|561|642|lamp on|off")
    ACQ[sub] = lowercase(parts[3]) == "on"
    presets_status()
    return true
end

function focus_command(parts)
    length(parts) >= 2 || error("focus low|high | focus 405|488|561|642|lamp on|off")
    sub = lowercase(parts[2])
    sub in ("low", "high") && return focus_apply(sub)
    haskey(FOCUS, sub) || error("focus 405|488|561|642|lamp on|off")
    length(parts) >= 3 || error("focus $sub on|off")
    FOCUS[sub] = lowercase(parts[3]) == "on"
    presets_status()
    return true
end

# true = handled here; false = let rig_session handle it too
function lights_command(cmd, parts)
    try
        if cmd == "help"
            println("405 on|off|power <mW> | lamp on [V]|off | shutter 488|561 open|close")
            println("561 on|off|power <mW after ND>|nd <1-6>|status | off (all lights off, shutters closed)")
            println("405|488|561|642 low|high [mW]   set or show a power preset")
            println("focus 405|488|561|642|lamp on|off | focus low|high | presets")
            println("acq 405|488|561|642|lamp on|off    lights used during an acquisition run")
            return false
        elseif cmd == "status"
            lights_status(); return false
        elseif cmd == "off"
            lights_safe!(); println("  all lights off, shutters closed"); return true
        elseif cmd == "presets"
            presets_status(); return true
        elseif cmd == "focus"
            return focus_command(parts)
        elseif cmd == "acq"
            return acq_command(parts)
        elseif cmd in ("405","488","561","642") && length(parts) >= 2 && lowercase(parts[2]) in ("low","high")
            return preset_command(cmd, parts)
        elseif cmd == "405"
            sub = lowercase(parts[2])
            if sub == "on"
                LS[:l405_on] = true
            elseif sub == "off"
                LS[:l405_on] = false
            elseif sub == "power"
                req = parse(Float64, parts[3])
                mw = clamp(req, L405_MIN, L405_MAX)
                mw != req && println("  clamped $req -> $mw mW (range $L405_MIN-$L405_MAX)")
                LS[:l405_mw] = mw
            else
                error("405 on|off|power <mW>")
            end
            apply405!(); lights_status(); return true
        elseif cmd == "561"
            sub = lowercase(parts[2])
            if sub == "nd"
                hasnd() || error("ND wheel not available (see the startup message)")
                k = parse(Int, parts[3])
                reopen = LS[:sh561]
                reopen && sh!(:sh561, false)
                try
                    nd_setfilter!(LT[:nd], k); LS[:nd] = k
                finally
                    reopen && sh!(:sh561, true)
                end
                lights_status(); return true
            end
            has561() || error("561 serial not available (see the startup message)")
            s = LT[:s561]
            if sub == "on"
                LSI.light_on(s); sh!(:sh561, true)
                LS[:s561_on] = true; LS[:sh561] = true
            elseif sub == "off"
                sh!(:sh561, false); LSI.light_off(s)
                LS[:s561_on] = false; LS[:sh561] = false
            elseif sub == "power"
                s561_setpower!(parse(Float64, parts[3]))
            elseif sub == "status"
                for q in ("?STA", "?L", "?SP", "?P", "?F")
                    println("  $(rpad(q,5)) -> $(CS.query(s, q))")
                end
                hasnd() && println("  ND    -> filter $(nd_current(LT[:nd])) (servo read-back)")
                println("  (STA: 1 startup, 2 warmup, 3 standby, 4 laser on, 5 ready, 6 error)")
                return true
            else
                error("561 on|off|power <mW>|nd <1-6>|status")
            end
            lights_status(); return true
        elseif cmd == "642"
            return cmd642(parts)
        elseif cmd == "488"
            return cmd488(parts)
        elseif cmd == "lamp"
            sub = lowercase(parts[2])
            if sub == "on"
                length(parts) > 2 && (LS[:lamp_v] = clamp(parse(Float64, parts[3]), 0.0, LAMP_VMAX))
                LS[:lamp_on] = true
            elseif sub == "off"
                LS[:lamp_on] = false
            else
                error("lamp on [V] | lamp off")
            end
            applylamp!(); lights_status(); return true
        elseif cmd == "shutter"
            length(parts) >= 3 || error("shutter 488|561 open|close")
            w = parts[2]; sub = lowercase(parts[3])
            sub in ("open", "close") || error("shutter 488|561 open|close")
            key = w == "488" ? :sh488 : w == "561" ? :sh561 : error("shutter 488|561 open|close")
            sh!(key, sub == "open")
            lights_status(); return true
        end
    catch e
        println("  error: ", e isa ErrorException ? e.msg : e)
        return true
    end
    return false
end
include(joinpath(@__DIR__, "rig_488.jl"))
include(joinpath(@__DIR__, "rig_642.jl"))
