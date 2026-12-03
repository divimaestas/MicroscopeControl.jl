# Traced when the sysimage is built, so the GUI's own drawing is compiled in
# rather than on every launch. Mirrors what tirf_srcollect.jl actually builds.
using GLMakie, Statistics, Printf
GLMakie.activate!()
img  = Observable(rand(UInt16, 512, 512))
clim = Observable((0.0, 65535.0))
msg  = Observable("ready")
f = Figure(size=(900,700))
ax = Axis(f[1,1], aspect=DataAspect(), yreversed=true)
hidedecorations!(ax)
hm = image!(ax, img, colormap=:grays, colorrange=clim)
Colorbar(f[1,2], hm, width=14)
Label(f[2,1:2], msg, halign=:left, tellwidth=false)
P = f[1:3,3] = GridLayout()
Label(P[1,1], "x"); Textbox(P[1,2], stored_string="1", validator=Float64)
Toggle(P[2,1]); Button(P[2,2], label="b")
Menu(P[3,1], options=["No Registration","Registration"], default="No Registration")
try Checkbox(P[3,2], checked=true) catch; end
for ia in (:rectanglezoom, :dragpan, :limitreset, :scrollzoom)
    try deregister_interaction!(ax, ia) catch end
end
scr = display(GLMakie.Screen(size=(900,700)), f)
for _ in 1:20
    img[] = rand(UInt16, 512, 512)
    sleep(0.02)
end
autolimits!(ax)
sleep(1)
GLMakie.closeall()
