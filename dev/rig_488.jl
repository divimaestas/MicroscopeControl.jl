# rig_488.jl -- 488 NewPort Cyan for rig_lights.jl, following MIC_TIRFLaser488.m.
# The laser itself runs from its own controller (no software on/off).
# On/off = shutter P0/L4. Power = two ND wheels (Dynamixel ID 1, ID 2) in series,
# nominal 100 mW x T1 x T2 (MATLAB's MaxPower). Wheel 2 slot 3 is faulty (MATLAB note):
# filter 3 always goes on wheel 1, and the (3,3) pair is not used.
const W488_MAX = 100.0
const W488_COMBOS = [(i, j) for i in 1:6 for j in i:6 if !(i == 3 && j == 3)]
w488_power(c) = W488_MAX * W488_TRANS[c[1]] * W488_TRANS[c[2]]
w488_wheels(c) = c[2] == 3 ? (3, c[1]) : c

function w488_init!()
    LS[:w488] = nothing
    hasnd() || return
    try
        LS[:w488] = (nd_current(LT[:nd], 1), nd_current(LT[:nd], 2))
    catch e
        println("488 wheels: could not read (", e isa ErrorException ? e.msg : e, ")")
    end
end

function w488_status()
    w = get(LS, :w488, nothing)
    wl = w === nothing ? "wheels n/a" :
         "wheels $(w[1]),$(w[2]) -> ~$(round(W488_MAX * W488_TRANS[w[1]] * W488_TRANS[w[2]], sigdigits=3)) mW nominal"
    println("  488          shutter $(oc(LS[:sh488]))  $wl")
end

function w488_set!(k1, k2)
    hasnd() || error("ND wheels not available (see the startup message)")
    k2 == 3 && error("488 wheel 2 slot 3 is faulty: put filter 3 on wheel 1")
    reopen = LS[:sh488]
    reopen && sh!(:sh488, false)                 # no flash while the wheels turn
    try
        nd_setfilter!(LT[:nd], k1, 1)
        nd_setfilter!(LT[:nd], k2, 2)
        LS[:w488] = (k1, k2)
    finally
        reopen && sh!(:sh488, true)
    end
end

function cmd488(parts)
    sub = lowercase(parts[2])
    if sub == "on"
        sh!(:sh488, true)
    elseif sub == "off"
        sh!(:sh488, false)
    elseif sub == "power"
        req = parse(Float64, parts[3])
        c = W488_COMBOS[argmin([abs(w488_power(x) - req) for x in W488_COMBOS])]
        w = w488_wheels(c)
        w488_set!(w[1], w[2])
        println("  requested $req mW -> nearest $(round(w488_power(c), sigdigits=3)) mW nominal")
    elseif sub == "nd"
        w488_set!(parse(Int, parts[3]), parse(Int, parts[4]))
    else
        error("488 on|off|power <mW>|nd <wheel1 filter> <wheel2 filter>")
    end
    lights_status(); return true
end
