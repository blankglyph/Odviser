package desktop

import "core:math"
import sdl "vendor:sdl3"

Vector2 :: [2]f32
Rectangle :: struct { x,y,width,height:f32 }
Color :: struct { r,g,b,a:u8 }
vertices: [dynamic]sdl.Vertex

flush :: proc() {
    if len(vertices)==0 { return }
    _=sdl.RenderGeometry(state.renderer,nil,raw_data(vertices),i32(len(vertices)),nil,0)
    clear(&vertices)
}
clear_background :: proc(c:Color) {
    _=sdl.SetRenderDrawColor(state.renderer,c.r,c.g,c.b,c.a)
    _=sdl.RenderClear(state.renderer)
}
set_clip :: proc(x,y,w,h:i32) {
    flush()
    rect:=pixel_clip(x,y,w,h,state.scale)
    _=sdl.SetRenderClipRect(state.renderer,&rect)
}
pixel_clip :: proc(x,y,w,h:i32,scale:f32)->sdl.Rect {
    left,top:=i32(math.round(f32(x)*scale)),i32(math.round(f32(y)*scale))
    right,bottom:=i32(math.round(f32(x+w)*scale)),i32(math.round(f32(y+h)*scale))
    return {left,top,max(0,right-left),max(0,bottom-top)}
}
clear_clip :: proc() { flush(); _=sdl.SetRenderClipRect(state.renderer,nil) }
contains :: proc(p:Vector2,r:Rectangle)->bool {
    return p.x>=r.x && p.y>=r.y && p.x<r.x+r.width && p.y<r.y+r.height
}
overlaps :: proc(a,b:Rectangle)->bool {
    return a.x<b.x+b.width && b.x<a.x+a.width && a.y<b.y+b.height && b.y<a.y+a.height
}
distance :: proc(a,b:Vector2)->f32 { d:=b-a; return math.sqrt(d.x*d.x+d.y*d.y) }
segments_intersect :: proc(a,b,c,d:Vector2,point:^Vector2)->bool {
    ab:=b-a; cd:=d-c
    det:=ab.x*cd.y-ab.y*cd.x
    if det==0 { return false }
    delta:=c-a
    t:=(delta.x*cd.y-delta.y*cd.x)/det
    u:=(delta.x*ab.y-delta.y*ab.x)/det
    if t<0 || t>1 || u<0 || u>1 { return false }
    point^=a+ab*t
    return true
}
triangle :: proc(a,b,c:Vector2,tint:Color) {
    col:=sdl.FColor{f32(tint.r)/255,f32(tint.g)/255,f32(tint.b)/255,f32(tint.a)/255}
    p,q,r:=a*state.scale,b*state.scale,c*state.scale
    append(&vertices,sdl.Vertex{{p.x,p.y},col,{}},sdl.Vertex{{q.x,q.y},col,{}},sdl.Vertex{{r.x,r.y},col,{}})
}
fill_rect :: proc(r:Rectangle,c:Color) {
    if r.width<=0 || r.height<=0 { return }
    fill_band(r.x,r.x+r.width,r.y,r.x,r.x+r.width,r.y+r.height,c)
}

// A trapezoid and a rectangle use the same two triangles in the SDL batch.
fill_band :: proc(x1,x2,y1,x3,x4,y2:f32,c:Color) {
    scale:=state.scale
    tint:=sdl.FColor{f32(c.r)/255,f32(c.g)/255,f32(c.b)/255,f32(c.a)/255}
    a:=sdl.Vertex{{x1*scale,y1*scale},tint,{}}
    b:=sdl.Vertex{{x2*scale,y1*scale},tint,{}}
    d:=sdl.Vertex{{x3*scale,y2*scale},tint,{}}
    e:=sdl.Vertex{{x4*scale,y2*scale},tint,{}}
    append(&vertices,a,b,e,a,e,d)
}

fill_surface :: proc(r:Rectangle,cut:f32,c:Color) {
    if r.width<=0 || r.height<=0 { return }
    edge:=min(cut,r.width/2,r.height/2)
    if edge<=0 { fill_rect(r,c); return }
    x,y,right,bottom:=r.x,r.y,r.x+r.width,r.y+r.height
    fill_band(x+edge,right-edge,y,x,right,y+edge,c)
    if r.height>2*edge { fill_band(x,right,y+edge,x,right,bottom-edge,c) }
    fill_band(x,right,bottom-edge,x+edge,right-edge,bottom,c)
}
rect_i :: proc(x,y,w,h:i32,c:Color) { fill_rect({f32(x),f32(y),f32(w),f32(h)},c) }
outline :: proc(r:Rectangle,t:f32,c:Color) {
    fill_rect({r.x,r.y,r.width,t},c); fill_rect({r.x,r.y+r.height-t,r.width,t},c)
    fill_rect({r.x,r.y+t,t,r.height-2*t},c); fill_rect({r.x+r.width-t,r.y+t,t,r.height-2*t},c)
}
line :: proc(a,b:Vector2,t:f32,c:Color) {
    length:=distance(a,b)
    if length<0.001 { return }
    v:=Vector2{a.y-b.y,b.x-a.x}*(t/(2*length))
    triangle(a+v,a-v,b-v,c); triangle(a+v,b-v,b+v,c)
}
circle :: proc(p:Vector2,r:f32,c:Color,inner_radius:f32=0) {
    if r<=1 { fill_rect({p.x-r,p.y-r,2*r,2*r},c); return }
    count:=clamp(int(r*2),12,64)
    prev:=Vector2{1,0}
    for i in 1..=count {
        angle:=f32(i)*(2*math.PI/f32(count))
        next:=Vector2{math.cos(angle),math.sin(angle)}
        a,b:=p+r*prev,p+r*next
        if inner_radius>0 {
            d,e:=p+inner_radius*prev,p+inner_radius*next
            triangle(a,b,e,c); triangle(a,e,d,c)
        } else { triangle(p,a,b,c) }
        prev=next
    }
}
// Submit the visible grid as solid rectangles, keeping its two-pixel dots at every zoom.
dot_grid :: proc(area:Rectangle,origin:Vector2,step:f32,c:Color) {
    if area.width<=0 || area.height<=0 || step<=0 { return }
    flush()
    _=sdl.SetRenderDrawColor(state.renderer,c.r,c.g,c.b,c.a)
    dots:[512]sdl.FRect = ---
    count:=0
    scale:=state.scale
    top:=area.y+math.mod(origin.y-area.y,step)
    for x:=area.x+math.mod(origin.x-area.x,step); x<area.x+area.width; x+=step {
        left:=f32(i32(x)-1)*scale
        for y:=top; y<area.y+area.height; y+=step {
            dots[count]={left,f32(i32(y)-1)*scale,2*scale,2*scale}
            count+=1
            if count==len(dots) {
                _=sdl.RenderFillRects(state.renderer,&dots[0],i32(count))
                count=0
            }
        }
    }
    if count>0 { _=sdl.RenderFillRects(state.renderer,&dots[0],i32(count)) }
}
circle_i :: proc(x,y:i32,r:f32,c:Color) { circle({f32(x),f32(y)},r,c) }
cubic_point :: proc(a,b,c,d:Vector2,t:f32)->Vector2 {
    u:=1-t
    return a*(u*u*u)+b*(3*u*u*t)+c*(3*u*t*t)+d*(t*t*t)
}
cubic :: proc(a,b,c,d:Vector2,width:f32,color:Color) {
    // Linear interpolation error is bounded by max(|B''|)/(8*n*n).
    // Use the control polygon to keep subpixel bends smooth at each display scale.
    u,v:=a-2*b+c,b-2*c+d
    bend:=max(math.abs(u.x)+math.abs(u.y),math.abs(v.x)+math.abs(v.y))
    segments:=clamp(int(math.ceil(math.sqrt(2*bend*state.scale))),1,24)
    prev:=a
    for i in 1..=segments {
        p:=cubic_point(a,b,c,d,f32(i)/f32(segments))
        line(prev,p,width,color)
        prev=p
    }
}
// One strip with shared cross sections keeps the translucent stroke from
// leaving gaps or blending twice at the joints.
stroke_wire :: proc(start,end:Vector2,width:f32,color:Color,dashed:=false) {
    if start==end || width<=0 || color.a==0 { return }
    scale:=state.scale
    delta:=end-start
    straight:=delta.x==0 || delta.y==0
    mid:=(start.x+end.x)*0.5
    control1,control2:=Vector2{mid,start.y},Vector2{mid,end.y}
    // Bound the centerline's interpolation error to about a quarter pixel.
    bend:=math.abs(delta.x)*0.5+math.abs(delta.y)
    segments:=1 if straight else clamp(int(math.ceil(math.sqrt(3*bend*scale))),2,128)
    if dashed {
        previous:=start
        drawing:=true
        remaining:=f32(7)
        for i in 1..=segments {
            t:=f32(i)/f32(segments)
            next:=start+delta*t if straight else cubic_point(start,control1,control2,end,t)
            d:=next-previous
            length:=math.sqrt(d.x*d.x+d.y*d.y)
            for offset:=f32(0); offset<length; {
                span:=min(remaining,length-offset)
                if drawing { line(previous+d*(offset/length),previous+d*((offset+span)/length),width,color) }
                offset+=span; remaining-=span
                if remaining==0 { drawing=!drawing; remaining=7 if drawing else 5 }
            }
            previous=next
        }
        return
    }

    tint:=sdl.FColor{f32(color.r)/255,f32(color.g)/255,f32(color.b)/255,f32(color.a)/255}
    transparent:=tint
    transparent.a=0
    half:=width/2
    feather:=min(f32(0.5)/scale,half)
    offsets:=[4]f32{-half-feather,-half+feather,half-feather,half+feather}
    tints:=[4]sdl.FColor{transparent,tint,tint,transparent}

    previous:[4]sdl.Vertex
    for i in 0..=segments {
        t:=f32(i)/f32(segments)
        point:=start+delta*t
        tangent:=delta
        if !straight {
            point=cubic_point(start,control1,control2,end,t)
            u:=1-t
            tangent={delta.x*0.5*(u*u+t*t),2*u*t*delta.y}
        }
        length:=math.sqrt(tangent.x*tangent.x+tangent.y*tangent.y)
        normal:=Vector2{-tangent.y,tangent.x}/length
        section:[4]sdl.Vertex
        for offset,j in offsets {
            p:=(point+normal*offset)*scale
            section[j]={{p.x,p.y},tints[j],{}}
        }
        if i>0 {
            for band in 0..<3 {
                a,b:=previous[band],previous[band+1]
                c,d:=section[band+1],section[band]
                append(&vertices,a,b,c,a,c,d)
            }
        }
        previous=section
    }
}

wire :: proc(a,b:Vector2,width:f32,color:Color) {
    if a.y==b.y || a.x==b.x { line(a,b,width,color); return }
    x:=(a.x+b.x)/2
    cubic(a,{x,a.y},{x,b.y},b,width,color)
}
