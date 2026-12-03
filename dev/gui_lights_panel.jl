# gui_lights_panel.jl -- LIGHT SOURCE panel for tirf_srcollect.jl.
# Laid out as MIC_TIRF_SRcollect's panel: one COLUMN per light, rows for the
# focus and acquisition flags and the Low/High presets, range line underneath.
# Flags and presets live in rig_lights.jl (FOCUS, ACQ, PRESETS) and are shared
# with the CLI, so `focus 405 on` and this panel set the same thing.
# Included at top level: P, nr(), hdr(), note(), msg come from tirf_srcollect.jl.
# Grid columns: 1 = row label, 2..6 = 405, 488, 561, 642, Lamp.

guisafe(f) = try f(); true catch e
    msg[] = "light error: $(e isa ErrorException ? e.msg : e)"; false end
num(s) = tryparse(Float64, s)
rlbl(rr, t) = Label(P[rr,1], t; halign=:left, fontsize=10, tellwidth=false)

const WAVE = ("405", "488", "561", "642")
const COL  = Dict("405"=>2, "488"=>3, "561"=>4, "642"=>5, "lamp"=>6)
# Ranges as MATLAB shows them; lamp is a percentage of its 0-5 V level.
const RANGE = Dict("405"=>"[0.25, 8.5]\n(mW)", "488"=>"[0, 100]\n(mW)",
                   "561"=>"[0.125, 100]\n(mW)", "642"=>"[0, 80]\n(mW)",
                   "lamp"=>"[0, 100]\n(Percent)")

hdr("LIGHT SOURCE")

# --- column headers
rr = nr()
for (w, t) in (("405","405 nm"),("488","488 nm"),("561","561 nm"),("642","642 nm"),("lamp","Lamp"))
    Label(P[rr,COL[w]], t; fontsize=11, tellwidth=false)
end

# --- On during Focus
rr = nr(); rlbl(rr, "On during\nFocus")
cfoc = Dict{String,Any}()
for w in ("405","488","561","642","lamp")
    c = Checkbox(P[rr,COL[w]], checked=FOCUS[w])
    cfoc[w] = c
    on(c.checked) do v
        FOCUS[w] = v; msg[] = "focus $w $(v ? "on" : "off")"
    end
end

# --- On during Acquisition
rr = nr(); rlbl(rr, "On during\nAcquisition")
cacq = Dict{String,Any}()
for w in ("405","488","561","642","lamp")
    c = Checkbox(P[rr,COL[w]], checked=ACQ[w])
    cacq[w] = c
    on(c.checked) do v
        ACQ[w] = v; msg[] = "acq $w $(v ? "on" : "off")"
    end
end

# --- Low Power.  Lasers store a preset; the lamp stores its level directly.
rr = nr(); rlbl(rr, "Low Power")
tblow = Dict{String,Any}()
for w in WAVE
    k = Symbol("p", w, "_low")
    tb = Textbox(P[rr,COL[w]], stored_string=string(PRESETS[k]), width=52, validator=Float64)
    tblow[w] = tb
    on(tb.stored_string) do s
        v = num(s); v === nothing && return
        PRESETS[k] = v; msg[] = "$w low preset $v mW"
    end
end
tblamp = Textbox(P[rr,COL["lamp"]], stored_string=string(LS[:lamp_v]), width=52, validator=Float64)
on(tblamp.stored_string) do s
    v = num(s); v === nothing && return
    guisafe() do
        LS[:lamp_v] = clamp(v, 0.0, LAMP_VMAX); applylamp!(); msg[] = "lamp level $(LS[:lamp_v]) V"
    end
end

# --- High Power.  No lamp cell, as in MATLAB: the lamp has a single level.
rr = nr(); rlbl(rr, "High Power")
tbhigh = Dict{String,Any}()
for w in WAVE
    k = Symbol("p", w, "_high")
    tb = Textbox(P[rr,COL[w]], stored_string=string(PRESETS[k]), width=52, validator=Float64)
    tbhigh[w] = tb
    on(tb.stored_string) do s
        v = num(s); v === nothing && return
        PRESETS[k] = v; msg[] = "$w high preset $v mW"
    end
end

# --- range line
rr = nr(); rlbl(rr, "[MinPower,\nMaxPower]")
for w in ("405","488","561","642","lamp")
    Label(P[rr,COL[w]], RANGE[w]; fontsize=8, tellwidth=false)
end

# MATLAB has no per-light on/off: lights go on through Focus Lamp / Focus Laser
# (the focus flags), or through START (the acquisition flags).
syncstate!() = nothing



