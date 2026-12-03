# reg3d.jl -- 3D active registration: hold the sample in place across a long run.
#
# A port of mic.ActiveReg3D (matlab-instrument-control). Same method and the same
# constants; the differences are noted where they occur.
#
# How it works. Before a run, takerefstack! walks the piezo through a Z stack around
# the current position under the lamp and keeps every plane, plus the one at the
# starting Z as the in-focus reference. Then, before each sequence, align!:
#   1. grabs a frame, whitens it (subtract mean, divide by sd) and cross-correlates
#      it against every plane of the reference stack; the plane with the largest
#      correlation peak is roughly the current Z,
#   2. fits a cubic through the correlation peaks of the nine planes around it and
#      takes the vertex, giving a sub-plane Z estimate,
#   3. moves Z by that error, clamped to MAXZSHIFT,
#   4. grabs again and cross-correlates against the in-focus reference to get the XY
#      shift in pixels, scales by PIXELSIZE, and moves XY clamped to MAXXYSHIFT.
#
# Edges are cropped by CROP px before every correlation: the frame borders carry
# readout artefacts that would otherwise dominate the peak.
#
# Stage and camera come from the including file: moveto(um, axis), readpos(axis, h)
# and grab(). Axis numbering is 1=x, 2=y, 3=z, as in rig_session.jl.

using FFTW, Statistics

# --- constants, all from mic.ActiveReg3D's property block -------------------
const PIXELSIZE   = 0.124     # micron per camera pixel (its calibrate() measures this)
const ZSTACK_MAXDEV = 0.5     # micron, half-range of the reference stack
const ZSTACK_STEP   = 0.05    # micron, spacing of its planes -> 21 planes
const TOL_X = 0.005           # micron, below this no X correction is made
const TOL_Y = 0.005           # micron
const TOL_Z = 0.01            # micron
const MAXITER    = 10
const MAXXYSHIFT = 0.002      # micron, per-call clamp on the XY move
const MAXZSHIFT  = 0.1        # micron, per-call clamp on the Z move
const CROP = 10               # px trimmed from each edge before correlating

# --- state ------------------------------------------------------------------
const REG = Dict{Symbol,Any}(
    :on         => false,     # the No Registration / Registration choice
    :stack      => nothing,   # Array{Float32,3}, the reference Z stack
    :infocus    => nothing,   # Matrix{Float32}, its plane at the starting Z
    :zpos       => Float64[], # the Z of each plane, micron
    :ifocus     => 0,         # index of the in-focus plane
    :history    => Vector{NTuple{3,Float64}}(),   # error signal per call, micron
)

hasref() = REG[:stack] !== nothing

"Crop the edges and whiten: zero mean, unit standard deviation."
function whiten(img)
    a = Float32.(@view img[CROP+1:end-CROP, CROP+1:end-CROP])
    m = mean(a); s = std(a)
    return s == 0 ? a .- m : (a .- m) ./ s
end

"Peak of the cross-correlation of two whitened images, normalised by pixel count."
function ccpeak(ref, cur)
    cc = abs.(ifft(fft(ref) .* conj(fft(cur))))
    return maximum(cc) / length(cur)
end

"""
    takerefstack!(h)

Walk Z from -ZSTACK_MAXDEV to +ZSTACK_MAXDEV about the current position, keeping a
frame at each step, and return to where it started. The plane at the starting Z is
the in-focus reference used for the XY shift.
"""
function takerefstack!(h)
    x0, y0, z0 = readpos(1,h), readpos(2,h), readpos(3,h)
    zs = collect((z0 - ZSTACK_MAXDEV):ZSTACK_STEP:(z0 + ZSTACK_MAXDEV))
    stack = Array{Float32}(undef, 0, 0, 0)
    frames = Matrix{Float32}[]
    for (n, z) in enumerate(zs)
        moveto(x0, 1); moveto(y0, 2); moveto(z, 3)
        n == 1 && sleep(0.2)          # the first move is the long one
        f = grab(); f === nothing && error("registration: capture failed building the reference stack")
        push!(frames, Float32.(f))
    end
    moveto(x0, 1); moveto(y0, 2); moveto(z0, 3)
    sleep(0.2)
    REG[:stack]  = cat(frames...; dims=3)
    REG[:zpos]   = zs
    REG[:ifocus] = argmin(abs.(zs .- z0))
    REG[:infocus] = frames[REG[:ifocus]]
    return length(zs)
end

"""
    findz(h) -> Float64

The Z, in micron, at which the current view best matches the reference stack. Found
by correlating against every plane, then fitting a cubic through the peaks of the
nine planes around the best one and taking its vertex.
"""
function findz(h)
    f = grab(); f === nothing && error("registration: capture failed finding Z")
    cur = whiten(f)
    zs  = REG[:zpos]; N = length(zs)
    ac  = [ccpeak(whiten(@view REG[:stack][:,:,i]), cur) for i in 1:N]
    i   = argmax(ac)
    a, b = max(1, i-4), min(N, i+4)
    length(a:b) < 4 && return zs[i]
    # cubic fit of peak height against Z; its stationary point is the best focus
    p = _polyfit(zs[a:b] .- zs[i], ac[a:b], 3)
    d = (p[3]^2 - 3*p[4]*p[2])
    d < 0 && return zs[i]
    return zs[i] + (-sqrt(d) - p[3]) / (3*p[4])
end

"Least-squares polynomial fit, returning coefficients lowest order first."
function _polyfit(x, y, deg)
    A = reduce(hcat, [x .^ k for k in 0:deg])
    return A \ collect(y)
end

"""
    findxy(h) -> (dx, dy)

Shift of the current view from the in-focus reference, in micron. The correlation
peak is located to the pixel, then refined by a parabola through its neighbours --
mic.ActiveReg3D uses dipimage's iterative findshift for the same purpose.
"""
function findxy(h)
    f = grab(); f === nothing && error("registration: capture failed finding XY")
    ref = whiten(REG[:infocus]); cur = whiten(f)
    cc  = real.(ifft(fft(cur) .* conj(fft(ref))))
    pk  = argmax(cc); ny, nx = size(cc)
    sy, sx = pk[1], pk[2]
    sub(c, m, p) = (den = (m - 2c + p); den == 0 ? 0.0 : 0.5 * (m - p) / den)
    dy = sy + sub(cc[sy,sx], cc[mod1(sy-1,ny),sx], cc[mod1(sy+1,ny),sx])
    dx = sx + sub(cc[sy,sx], cc[sy,mod1(sx-1,nx)], cc[sy,mod1(sx+1,nx)])
    # wrap: a peak past the midpoint is a negative shift
    dy > ny/2 && (dy -= ny); dx > nx/2 && (dx -= nx)
    return (dx - 1) * PIXELSIZE, (dy - 1) * PIXELSIZE
end

"""
    align!(h) -> (ex, ey, ez)

Correct Z, then XY, once. Returns the error signal in micron. Each axis moves by at
most MAXZSHIFT / MAXXYSHIFT, and not at all inside its tolerance.
"""
function align!(h)
    hasref() || error("registration: no reference stack -- press Take Reference first")
    zfit = findz(h)
    ez   = REG[:zpos][REG[:ifocus]] - zfit
    if abs(ez) > TOL_Z
        z = readpos(3,h) + sign(ez) * min(MAXZSHIFT, abs(ez))
        moveto(z, 3); sleep(0.05)
    end
    ex, ey = findxy(h)
    abs(ex) > TOL_X && moveto(readpos(1,h) + sign(ex) * min(MAXXYSHIFT, abs(ex)), 1)
    abs(ey) > TOL_Y && moveto(readpos(2,h) + sign(ey) * min(MAXXYSHIFT, abs(ey)), 2)
    push!(REG[:history], (ex, ey, ez))
    return (ex, ey, ez)
end
