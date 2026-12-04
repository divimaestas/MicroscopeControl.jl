# TIRF SR Collect - two windows: controls (like gui.m) + live camera display.
using Dates, GLMakie, HDF5, Printf, Statistics, Logging, MicroscopeControl
const MC = MicroscopeControl
include(joinpath(@__DIR__, "rig_lights.jl"))
M = MC.HardwareImplementations.DCAM4
const LOCALDIR = joinpath(homedir(), "Desktop", "Data", "TIRF")
const ROIS = [
 "Full"=>(0,0,2048,2048), "Left"=>(0,0,1024,2048), "Right"=>(1024,0,1024,2048),
 "Left Center"=>(0,512,1024,1024), "Right Center"=>(1024,512,1024,1024),
 "Center Horizontally"=>(512,512,1024,1024), "Left Top"=>(0,0,1024,1024),
 "Left Bottom"=>(0,1024,1024,1024), "Right Top"=>(1024,0,1024,1024),
 "Right Bottom"=>(1024,1024,1024,1024), "Top"=>(0,0,2048,1024),
 "Bottom"=>(0,1024,2048,1024), "Center256"=>(896,896,256,256)]
const LASERS = [("405",0.0,10.0),("488",0.0,100.0),("561",0.0,100.0),("642",0.0,80.0)]

# The stage is the package's MCLStage, not our own ccalls into libmadlib: the
# package resolves that library per platform (Madlib.dll on Windows,
# libmadlib.so on Linux), so the same code runs on the Windows rig.
# readpos(axis, h) and moveto(um, axis) keep their signatures, so the jog
# buttons and reg3d.jl are unchanged. Axis numbering is 1=x, 2=y, 3=z.
mkpath(LOCALDIR)
stage = MCLStage()
h = with_logger(ConsoleLogger(stderr, Logging.Warn)) do
    initialize(stage)              # takes the handle, reads the ranges, targets = current position
end
h == 0 && error("stage: no Nano-Drive found (powered and on USB?)")
quietstage(f) = with_logger(ConsoleLogger(stderr, Logging.Warn)) do; f(); end
stagerange(a) = (stage.range_x, stage.range_y, stage.range_z)[a]
readpos(a, _h=nothing) = quietstage(() -> getposition(stage)[a])
function moveto(t, a)
    lo, hi = stagerange(a)
    xyz = collect(readpos.(1:3))
    xyz[a] = clamp(t, lo, hi)
    quietstage(() -> move(stage, xyz[1], xyz[2], xyz[3]))
    sleep(0.4)                       # the settle this rig has always used
    return readpos(a)
end
cam = M.DCAM4Camera(0); M.initialize(cam)
cam.exposure_time = 0.01; M.setexposuretime!(cam)
cam.roi = M.CameraROI(0,1024,1024,1024)
with_logger(ConsoleLogger(stderr, Logging.Error)) do
    lights_init!()   # its own line below says whether the 561 answered
end; atexit(() -> try lights_safe!() catch; end)
# Upstream DCAM4 getlastframe holds a per-camera acquisition lock with generation
# tracking (dcam4-0.2.7), so no outer lock is needed here.
grab() = (for _ in 1:3; im = M.capture(cam); im === nothing || return im; end; nothing)

img  = Observable(zeros(UInt16,1024,1024))
clim = Observable((0.0, 65535.0))
rng  = Observable("[0 0]")   # MATLAB's RangeDisplay: the frame's own [min max]
msg  = Observable("ready")
live = Observable(false); abrt = Observable(false); busy = Observable(false)
function show!(f)
    img[] = f
    lo, hi = extrema(f)
    rng[] = "[$lo $hi]"
    return nothing
end

# Percentile autoscale (as gui.jl does): a hot pixel must not crush the range.
# Both windows share `clim`, so a frame here and a saved sequence read the same.
const autoclim = Ref(false)     # off by default: a range that moves every frame cannot be read
function setclim!(f)
    v = vec(f)[1:max(1, length(f) ÷ 20000):end]
    lo, hi = quantile(Float64.(v), (0.005, 0.995))
    clim[] = (lo, max(hi, lo + 1))
    return nothing
end

# ---- ONE WINDOW: camera on the left, controls on the right ---------------
GLMakie.activate!(title="TIRF SR Collect")
fig = Figure(size=(1380,1180))
vax = Axis(fig[1,1], aspect=DataAspect(), yreversed=true)
hidedecorations!(vax)
# The live view always shows the whole frame: no click-drag zoom, no pan, no
# scroll zoom, no ctrl-click reset. Close inspection belongs in the results window.
for ia in (:rectanglezoom, :dragpan, :limitreset, :scrollzoom)
    deregister_interaction!(vax, ia)
end
vhm = image!(vax, img, colormap=:grays, colorrange=clim)
text!(vax, 50, 50; text=rng, color=RGBf(0,1,0), fontsize=16, align=(:left, :top))
Colorbar(fig[1,2], vhm, width=14)
Label(fig[2,1:2], msg, halign=:left, tellwidth=false)

# ---- results, in a window of its own, opened on demand -------------------
# Each sequence lands here as it is saved, so a run can be watched and compared
# against the live view without opening the files. Its own colour range: nothing
# done to the live view changes a sequence already taken.
rimg  = Observable(zeros(UInt16, 8, 8))
rmsg  = Observable("no sequence yet")
rdir  = Observable("")
rclim = Observable((0.0, 65535.0))
rhist = Vector{Tuple{Matrix{UInt16},String}}()   # one first frame per sequence, for the arrows
ridx  = Ref(0)
rax   = nothing                                   # built by openresults!
rscreen = nothing
function showidx!(i)
    (1 <= i <= length(rhist)) || return nothing
    ridx[] = i
    f, lab = rhist[i]
    rimg[] = f
    rax === nothing || autolimits!(rax)
    rmsg[] = "$lab   [$i/$(length(rhist))]"
    return nothing
end
function showresult!(f, label)
    push!(rhist, (f, label))
    showidx!(length(rhist))
    return nothing
end
function openresults!()
    global rax, rscreen
    if rscreen !== nothing
        try GLMakie.GLFW.focus(GLMakie.to_native(rscreen)); return nothing catch end
    end
    GLMakie.activate!(title="TIRF Results")
    rfig = Figure(size=(810,880))
    rax = Axis(rfig[1,1], aspect=DataAspect(), yreversed=true)
    hidedecorations!(rax)
    rhm = image!(rax, rimg, colormap=:grays, colorrange=rclim)
    Colorbar(rfig[1,2], rhm, width=14)
    colsize!(rfig.layout, 1, Fixed(720))     # same image size as the live view
    rowsize!(rfig.layout, 1, Fixed(720))
    Label(rfig[2,1:2], rmsg, halign=:left, tellwidth=false)
    Label(rfig[3,1:2], rdir, halign=:left, fontsize=10, color=:gray50, tellwidth=false)
    rnav  = GridLayout(rfig[4,1:2], tellwidth=false)
    rprev = Button(rnav[1,1], label="◀", width=60)
    rnext = Button(rnav[1,2], label="▶", width=60)
    rfit  = Button(rnav[1,3], label="Fit", width=60)
    on(rprev.clicks) do _; showidx!(ridx[] - 1); end
    on(rnext.clicks) do _; showidx!(ridx[] + 1); end
    on(rfit.clicks)  do _; rax === nothing || autolimits!(rax); end
    rscreen = display(GLMakie.Screen(size=(810,880)), rfig)
    showidx!(max(ridx[], length(rhist)))
    return nothing
end
bbar = GridLayout(fig[3,1:2], tellwidth=false)
b_results = Button(bbar[1,1], label="Results", width=120)

on(b_results.clicks) do _; openresults!(); end

P = fig[1:3,3] = GridLayout()
# The camera cell is square, as MATLAB's live window is (ImageSize * DisplayZoom),
# and the controls sit clear of the colorbar.
colsize!(fig.layout, 1, Fixed(720))
rowsize!(fig.layout, 1, Fixed(720))
colgap!(fig.layout, 2, 48)
r = 0
nr() = (global r += 1)
hdr(t) = Label(P[nr(),1:6], t; font=:bold, fontsize=13, halign=:left, tellwidth=false)
note(t,c) = Label(P[nr(),1:6], t; fontsize=9, color=c, halign=:left, tellwidth=false)

hdr("FILE")
Label(P[nr(),1],"Save Dir",halign=:left,fontsize=11)
tb_dir = Textbox(P[r,2:4], stored_string=LOCALDIR, width=230)
Label(P[nr(),1],"Base Name",halign=:left,fontsize=11)
tb_base = Textbox(P[r,2:4], stored_string="Cell1", width=230)

hdr("CAMERA")
Label(P[nr(),1],"ROI",halign=:left,fontsize=11)
mn_roi = Menu(P[r,2:4], options=first.(ROIS), default="Left Bottom", width=230)
on(mn_roi.selection) do s
    x,y,w,ht = last(ROIS[findfirst(q->first(q)==s,ROIS)])
    cam.roi = M.CameraROI(x,y,w,ht); msg[] = "ROI $s $(w)x$(ht)"
end
Label(P[nr(),1],"Exp Focus",halign=:left,fontsize=11)
tb_ef = Textbox(P[r,2:3], stored_string="0.01", width=110, validator=Float64)
Label(P[nr(),1],"Exp Seq",halign=:left,fontsize=11)
tb_es = Textbox(P[r,2:3], stored_string="0.01", width=110, validator=Float64)
Label(P[nr(),1],"Num Frames",halign=:left,fontsize=11)
tb_nf = Textbox(P[r,2:3], stored_string="10", width=110, validator=Int)

include(joinpath(@__DIR__, "reg3d.jl"))

# ---- REGISTRATION --------------------------------------------------------
# Brightfield drift correction between sequences, as mic.ActiveReg3D does it:
# one in-focus frame correlated against a reference Z stack for focus, and
# against the in-focus plane for XY. Off unless asked for.
hdr("REGISTRATION")
rr = nr()
b_takeref = Button(P[rr,1:3], label="Take Reference", width=180)
regmenu   = Menu(P[rr,4:6], options=["No Registration", "Registration"], default="No Registration")
on(regmenu.selection) do v
    REG[:on] = (v == "Registration")
    REG[:on] && !hasref() && (msg[] = "registration on -- take a reference first")
end
on(b_takeref.clicks) do _
    busy[] && return
    busy[] = true
    @async begin
        try
            stoplive!()
            lampwason = LS[:lamp_on]
            guisafe() do
                LS[:lamp_on] = true; applylamp!()
            end
            sleep(2.5)                     # MATLAB's LampWait before a reference
            msg[] = "taking reference stack..."
            n = takerefstack!(h)
            guisafe() do
                LS[:lamp_on] = lampwason; applylamp!()
            end
            msg[] = "reference stack: $n planes at $(ZSTACK_STEP) um"
        catch e; msg[] = "reference failed: $(e isa ErrorException ? e.msg : e)"
        finally; busy[] = false; startlive!() end
    end
end

include(joinpath(@__DIR__, "gui_lights_panel.jl"))

hdr("CONTROL")
Label(P[nr(),1],"Num Seq",halign=:left,fontsize=11)
tb_ns = Textbox(P[r,2:3], stored_string="5", width=110, validator=Int)
# Live view, as MATLAB does it: a focus button turns its light on and runs the camera.
# Live view as a running capture: the camera streams into its own ring buffer and
# we read the newest frame, instead of a start/stop per frame (which ran at ~1 fps).
function startlive!()
    live[] && return
    v = tryparse(Float64, tb_ef.displayed_string[])
    isnothing(v) || (cam.exposure_time = v; M.setexposuretime!(cam))
    M.live(cam; nframes=16)
    live[] = true
    @async while live[]
        f = M.getlastframe(cam)
        if f === nothing
            live[] = false; msg[] = "live stopped"
        else
            show!(f)
        end
        sleep(0.005); yield()
    end
end
function stoplive!()
    live[] || return
    live[] = false
    sleep(0.05)                 # let the reader task leave its wait
    try M.abort(cam) catch end
end
const focusing = Ref(false)

rr = nr()
b_foclamp = Button(P[rr,1:3], label="Focus Lamp", width=180, buttoncolor=RGBf(1,.98,.85))
b_foclow  = Button(P[rr,4:6], label="Focus Laser (Low)", width=180, buttoncolor=RGBf(1,.88,.90))
rr = nr()
b_lamp    = Button(P[rr,1:3], label="Lamp", width=180, buttoncolor=RGBf(1,.98,.85))
b_fochigh = Button(P[rr,4:6], label="Focus Laser (High)", width=180, buttoncolor=RGBf(.95,.25,.22))
rr = nr()
b_start = Button(P[rr,1:3], label="START", width=180, buttoncolor=RGBf(.20,.80,.25))
b_abort = Button(P[rr,4:6], label="ABORT", width=180, buttoncolor=RGBf(.90,.20,.80))

for (b, lvl) in ((b_foclow, "low"), (b_fochigh, "high"))
    on(b.clicks) do _
        busy[] && return
        if focusing[]
            focusing[] = false
            guisafe(() -> lights_safe!()); msg[] = "focus off"
        else
            focusing[] = true
            guisafe(() -> focus_apply(lvl)); msg[] = "focus $lvl -- click again for dark"
        end
    end
end
on(b_foclamp.clicks) do _
    busy[] && return
    if focusing[]
        focusing[] = false
        guisafe(() -> lights_safe!()); msg[] = "focus lamp off"
    else
        focusing[] = true
        guisafe() do
            LS[:lamp_on] = true; applylamp!()
        end
        msg[] = "focus lamp $(LS[:lamp_v]) V -- click again for dark"
    end
end
on(b_lamp.clicks) do _
    guisafe() do
        LS[:lamp_on] = !LS[:lamp_on]; applylamp!()
    end
    msg[] = "lamp $(onoff(LS[:lamp_on]))"
end
on(b_abort.clicks) do _; abrt[] = true; stoplive!(); msg[] = "ABORT"; end
on(b_start.clicks) do _
    busy[] && return
    stoplive!(); abrt[] = false
    busy[] = true
    b_start.label = "Acquiring…"
    @async begin
        try
            t0 = time()
            v = tryparse(Float64, tb_es.displayed_string[])
            isnothing(v) || (cam.exposure_time = v; M.setexposuretime!(cam))
            ns = parse(Int, tb_ns.displayed_string[]); nf = parse(Int, tb_nf.displayed_string[])
            stamp = Dates.format(now(),"yyyy-mm-dd_HHMMSS")
            dir = tb_dir.displayed_string[]
            mkpath(dir)
            # One file per acquisition, as MIC_TIRF_SRcollect does: each sequence is
            # its own dataset under Channel01/Zposition001, settings as attributes.
            h5file = joinpath(dir, "$(tb_base.displayed_string[])-$stamp.h5")
            rdir[] = h5file
            for w in ("405","488","561","642","lamp")      # ACQ flags: light the flagged ones at High
                try
                    if ACQ[w]
                        w == "lamp" ? lights_command("lamp", ["lamp","on",string(LS[:lamp_v])]) :
                                      (lights_command(w, [w,"power",string(PRESETS[Symbol("p",w,"_high")])]);
                                       lights_command(w, [w,"on"]))
                    end
                catch e; msg[] = "acq light $w: $(e isa ErrorException ? e.msg : e)" end
            end
            if REG[:on] && !hasref()      # no reference yet: take one, as part of starting
                msg[] = "registration: taking reference stack"
                lampwason = LS[:lamp_on]
                guisafe() do
                    LS[:lamp_on] = true; applylamp!()
                end
                sleep(2.5)                 # MATLAB's LampWait
                takerefstack!(h)
                guisafe() do
                    LS[:lamp_on] = lampwason; applylamp!()
                end
            end
            println("  startup: lights+setup took $(round(time()-t0, digits=2)) s")
            t1 = time()
            for s in 1:ns
                abrt[] && (msg[] = "aborted after $(s-1)/$ns"; break)
                # Burst capture, as MIC_TIRF_SRcollect does: the camera streams the whole
                # sequence into its own buffer, instead of a start/stop per frame.
                if REG[:on] && hasref()
                    msg[] = "seq $s/$ns  aligning"
                    try
                        ex, ey, ez = align!(h)
                        msg[] = @sprintf("seq %d/%d  drift x %.3f y %.3f z %.3f um", s, ns, ex, ey, ez)
                    catch e; msg[] = "align failed: $(e isa ErrorException ? e.msg : e)" end
                end
                msg[] = "seq $s/$ns  capturing $nf frames"
                M.sequence(cam, nf)
                while cam.is_running == 1
                    abrt[] && (M.abort(cam); break)
                    sleep(0.02)
                end
                abrt[] && break
                stack = M.getdata(cam)      # (height, width, nframes), [y, x, frame]
                stack === nothing && error("capture failed at seq $s")
                show!(Array(@view stack[:,:,1]))      # keep the live window moving during a run
                showresult!(Array(@view stack[:,:,1]),
                            @sprintf("%s   sequence %d/%d   mean %.1f   max %d",
                                     basename(h5file), s, ns,
                                     sum(Float64, stack)/length(stack), maximum(stack)))
                ca,_,_ = MC.export_state(cam)
                att = Dict{String,Any}("timestamp"=>stamp, "index"=>s, "n_frames"=>nf,
                    "ExpTime_Sequence"=>cam.exposure_time, "NumFrames"=>nf, "NumSequences"=>ns,
                    "LampPower"=>LS[:lamp_v], "ND_filter"=>LS[:nd], "Laser561_mW"=>LS[:s561_laser])
                for w in ("405","488","561","642")         # the eight Low/High presets
                    att["Laser$(w)Low"]  = PRESETS[Symbol("p",w,"_low")]
                    att["Laser$(w)High"] = PRESETS[Symbol("p",w,"_high")]
                end
                for w in ("405","488","561","642","lamp")  # which lights this run used
                    att["$(w)Aq"]    = ACQ[w]
                    att["$(w)Focus"] = FOCUS[w]
                end
                for (k,v) in ca; att["camera_$k"] = v end
                HDF5.h5open(h5file, isfile(h5file) ? "r+" : "w") do fid
                    g = haskey(fid,"Channel01/Zposition001") ? fid["Channel01/Zposition001"] :
                        HDF5.create_group(fid, "Channel01/Zposition001")
                    d = HDF5.create_dataset(g, @sprintf("Data%04d", s), eltype(stack), size(stack))
                    HDF5.write(d, stack)
                    for (k,v) in att; HDF5.attributes(d)[k] = v; end
                end
                msg[] = "saved sequence $s/$ns"
                println("  seq $s done at $(round(time()-t1, digits=2)) s")
            end
            guisafe(() -> lights_safe!())          # lights off, shutters closed, as MATLAB does
            abrt[] || (msg[] = "done -> $h5file")
        catch e; msg[] = "acquisition failed: $e"
        finally
            busy[] = false; b_start.label = "START"
            startlive!()          # the camera goes back to live the moment the run ends
        end
    end
end
# ---- STAGE ----------------------------------------------------------------
# Jog the piezo by hand: Z is focus, X and Y pan the field. One row per axis --
# label, position, then the four steps. Registration drives the same three axes
# between sequences when it is on.
hdr("STAGE")
stagelbl = Dict{Int,Observable{String}}()
for (ax, name) in ((1,"X"), (2,"Y"), (3,"Z"))
    local row = nr()
    Label(P[row,1], name, halign=:left, fontsize=11)
    lb = Observable(@sprintf("%.2f", readpos(ax,h)))
    stagelbl[ax] = lb
    Label(P[row,2], lb, halign=:right, fontsize=11)
    for (i, st) in enumerate((-1.0, -0.1, 0.1, 1.0))
        b = Button(P[row,i+2], label=string(st), width=44, fontsize=10)
        on(b.clicks) do _
            try lb[] = @sprintf("%.2f", moveto(readpos(ax,h)+st, ax))
            catch e; msg[] = "move failed: $e" end
        end
    end
end
zl = stagelbl[3]       # kept: other code refers to the Z readout by name

screen = display(GLMakie.Screen(size=(1380,1180)), fig)
startlive!()
println("Window open. Close it to shut down.")
wait(screen)
try lights_safe!(); lights_close!() catch e; @warn "lights shutdown failed" exception=e end
live[] = false
for a in 1:3; try moveto(0.0,a) catch; end; end
quietstage(() -> shutdown(stage)); M.abort(cam); M.shutdown(cam); println("clean")
