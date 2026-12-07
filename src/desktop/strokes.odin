package desktop

import "core:math"
import sdl "vendor:sdl3"

// Split only where the control polygon strays more than a fifth of a
// physical pixel from the chord. The depth limit bounds work at extreme zoom.
CURVE_DEPTH :: 8
Curve_Buffer :: [(1<<CURVE_DEPTH)+1]Vector2

segment_distance_squared :: proc(p,a,b:Vector2) -> f32 {
    d:=b-a; v:=p-a
    length:=d.x*d.x+d.y*d.y
    if length>0 { v-=d*clamp((v.x*d.x+v.y*d.y)/length,0,1) }
    return v.x*v.x+v.y*v.y
}

path_distance :: proc(points:[]Vector2,p:Vector2) -> f32 {
    best:=max(f32)
    for i in 1..<len(points) { best=min(best,segment_distance_squared(p,points[i-1],points[i])) }
    return math.sqrt(best)
}

cubic_points :: proc(buffer:^Curve_Buffer,a,b,c,d:Vector2,scale:=state.scale) -> []Vector2 {
    split :: proc(out:^Curve_Buffer,n:int,a,b,c,d:Vector2,tolerance:f32,depth:int) -> int {
        if depth==0 || (segment_distance_squared(b,a,d)<=tolerance && segment_distance_squared(c,a,d)<=tolerance) {
            out[n]=d
            return n+1
        }
        ab,bc,cd:=(a+b)*0.5,(b+c)*0.5,(c+d)*0.5
        l,r:=(ab+bc)*0.5,(bc+cd)*0.5
        mid:=(l+r)*0.5
        count:=split(out,n,a,ab,l,mid,tolerance,depth-1)
        return split(out,count,mid,r,cd,d,tolerance,depth-1)
    }
    buffer[0]=a
    error:=f32(0.2)/max(1,scale)
    count:=split(buffer,1,a,b,c,d,error*error,CURVE_DEPTH)
    return buffer[:count]
}

wire_points :: proc(buffer:^Curve_Buffer,a,b:Vector2) -> []Vector2 {
    mid:=(a.x+b.x)*0.5
    return cubic_points(buffer,a,{mid,a.y},{mid,b.y},b)
}

// Each section is shared by both adjoining spans. The center is solid and
// the two outer bands fade to zero over one physical pixel.
Stroke_Section :: [4]sdl.Vertex

stroke_span :: proc(batch:^[dynamic]sdl.Vertex,left,right:Stroke_Section) {
    for i in 0..<3 {
        a,b,c,d:=left[i],left[i+1],right[i+1],right[i]
        append(batch,a,b,c,a,c,d)
    }
}

stroke_path :: proc(points:[]Vector2,width:f32,color:Color,dashed:=false) {
    stroke_mesh(&vertices,points,width,color,dashed,state.scale)
}

// Optional unit normals lock the cut planes to the adjoining geometry.
// The first/last flattened chord can tilt away from the actual tangent.
stroke_mesh :: proc(batch:^[dynamic]sdl.Vertex,points:[]Vector2,width:f32,color:Color,dashed:bool,scale:f32,
                    start_normal:=Vector2{},end_normal:=Vector2{}) {
    if len(points)<2 || width<=0 || color.a==0 || scale<=0 { return }
    half:=width/2
    feather:=min(f32(0.5)/scale,half)
    offsets:=[4]f32{-half-feather,-half+feather,half-feather,half+feather}
    tint:=sdl.FColor{f32(color.r)/255,f32(color.g)/255,f32(color.b)/255,f32(color.a)/255}
    section :: proc(p,normal:Vector2,offsets:[4]f32,tint:sdl.FColor,scale:f32) -> (s:Stroke_Section) {
        for offset,i in offsets {
            v:=(p+normal*offset)*scale
            s[i]={{v.x,v.y},tint,{}}
        }
        s[0].color.a=0; s[3].color.a=0
        return
    }
    start:=points[0]
    previous:Stroke_Section
    normal:Vector2
    length:f32
    drawing:=true
    remaining:=f32(7)
    for i in 1..=len(points) {
        end:=start
        next:=normal
        span:f32
        if i<len(points) {
            end=points[i]; span=distance(start,end)
            if span<0.0001 { continue }
            next=Vector2{start.y-end.y,end.x-start.x}/span
        }
        if length==0 {
            previous=section(start,next if start_normal=={} else start_normal,offsets,tint,scale)
        } else {
            // Intersect the offset lines for an even stroke through bends.
            // Limit the miter at hairpins, including a complete reversal.
            join:=normal+next
            denom:=join.x*normal.x+join.y*normal.y
            if denom<0.001 { join=normal }
            else { join/=max(denom,math.sqrt(denom*0.5)) }
            if i==len(points) && end_normal!={} { join=end_normal }
            current:=section(start,join,offsets,tint,scale)
            if !dashed { stroke_span(batch,previous,current) }
            else {
                // Carry dash phase and shared sections through each bend.
                offset:=f32(0)
                left:=previous
                for offset<length {
                    step:=min(remaining,length-offset)
                    offset+=step
                    right:=current
                    if offset<length {
                        for j in 0..<4 {
                            a,b:=previous[j].position,current[j].position
                            right[j].position={a.x+(b.x-a.x)*offset/length,a.y+(b.y-a.y)*offset/length}
                        }
                    }
                    if drawing { stroke_span(batch,left,right) }
                    left=right
                    remaining-=step
                    if remaining<=0 { drawing=!drawing; remaining=7 if drawing else 5 }
                }
            }
            // On a reversal the next segment's two sides trade places.
            if denom<0.001 { current={current[3],current[2],current[1],current[0]} }
            previous=current
        }
        start=end; normal=next; length=span
    }
}

// File arrows can start with an extra bend and a straight run. Attach the
// shaft squarely to the source edge and the exact base of the arrowhead.
curved_arrow :: proc(a,b,c,base,tip,direction:Vector2,head,width:f32,color,head_color:Color,approach:[]Vector2=nil) {
    buffer:Curve_Buffer = ---
    curve:=cubic_points(&buffer,a,b,c,base)
    path:[2*len(Curve_Buffer)]Vector2 = ---
    if len(approach)>0 {
        assert(len(approach)<=len(Curve_Buffer))
        n:=copy(path[:],approach)
        n+=copy(path[n:],curve)
        curve=path[:n]
    }
    departure:=direction
    if length:=distance(a,b); length>0 { departure=(b-a)/length }
    start_normal:=Vector2{-departure.y,departure.x}
    end_normal:=Vector2{-direction.y,direction.x}
    stroke_mesh(&vertices,curve,width,color,false,state.scale,start_normal,end_normal)
    arrowhead(base,tip,direction,head*0.52,width,head_color)
}

// The two side edges and the exposed shoulders fade over one physical
// pixel. Keep the attachment to the shaft solid, even for translucent arrows.
arrowhead :: proc(base,tip,direction:Vector2,half_span,width:f32,color:Color) {
    arrowhead_mesh(&vertices,base,tip,direction,half_span,width,color,state.scale)
}

// Rotate the same triangle about its centroid. Snap that pivot to the
// physical pixel grid so a quarter turn preserves coverage on small icons.
disclosure_arrow :: proc(center:Vector2,span:f32,expanded:bool,color:Color) {
    scale:=state.scale
    if scale<=0 { return }
    pivot:=Vector2{math.round(center.x*scale),math.round(center.y*scale)}/scale
    direction:=Vector2{0,1} if expanded else Vector2{1,0}
    arrowhead(pivot-direction*(span/4),pivot+direction*(span/2),direction,span/2,0,color)
}

arrowhead_mesh :: proc(batch:^[dynamic]sdl.Vertex,base,tip,direction:Vector2,half_span,width:f32,color:Color,scale:f32) {
    length:=distance(base,tip)
    if length<=0 || half_span<=0 || scale<=0 || color.a==0 { return }
    normal:=Vector2{-direction.y,direction.x}
    slope:=half_span/length
    // Offset all three edges in their normal directions. The intersections
    // move farther along the axis at the tip than they do at the base.
    hyp:=math.sqrt(1+slope*slope)
    feather:=min(f32(0.5)/scale,0.9*half_span/(hyp+slope))
    tip_offset:=direction*(feather*hyp/slope)
    wing_offset:=feather*(hyp+slope)
    tint:=sdl.FColor{f32(color.r)/255,f32(color.g)/255,f32(color.b)/255,f32(color.a)/255}
    transparent:=tint; transparent.a=0
    vertex :: proc(p:Vector2,scale:f32,tint:sdl.FColor) -> sdl.Vertex {
        return {{p.x*scale,p.y*scale},tint,{}}
    }
    inner_tip:=vertex(tip-tip_offset,scale,tint)
    outer_tip:=vertex(tip+tip_offset,scale,transparent)
    center:=vertex(base,scale,tint)
    neck:=clamp(width*0.5-feather,0,half_span-wing_offset)
    for side in ([2]f32{-1,1}) {
        across:=normal*side
        inner:=vertex(base+direction*feather+across*(half_span-wing_offset),scale,tint)
        outer:=vertex(base-direction*feather+across*(half_span+wing_offset),scale,transparent)
        join:=vertex(base+across*neck,scale,tint)
        shoulder:=vertex(base-direction*feather+across*(neck+feather),scale,transparent)
        if width==0 {
            // A standalone triangle has no shaft interrupting the base edge.
            join=vertex(base+direction*feather,scale,tint)
            shoulder=vertex(base-direction*feather,scale,transparent)
        } else { append(batch,center,join,inner_tip) }
        append(batch,join,inner,inner_tip)
        append(batch,inner,outer,outer_tip,inner,outer_tip,inner_tip)
        append(batch,join,shoulder,outer,join,outer,inner)
    }
}

// The socket covers the full stroke, including its subpixel edge at low zoom.
connector_dot :: proc(center:Vector2,radius,width:f32,color:Color) {
    scale:=state.scale
    if scale<=0 || color.a==0 { return }
    r:=max(radius*scale,width*scale/2+1)
    steps:=clamp(int(math.ceil(r*2)),16,64)
    tint:=sdl.FColor{f32(color.r)/255,f32(color.g)/255,f32(color.b)/255,f32(color.a)/255}
    clear_tint:=tint; clear_tint.a=0
    p:=center*scale
    middle:=sdl.Vertex{{p.x,p.y},tint,{}}
    inner:=sdl.Vertex{{p.x+r-0.5,p.y},tint,{}}
    outer:=sdl.Vertex{{p.x+r+0.5,p.y},clear_tint,{}}
    for i in 1..=steps {
        angle:=f32(i)*(2*math.PI/f32(steps))
        unit:=Vector2{math.cos(angle),math.sin(angle)}
        a,b:=p+unit*(r-0.5),p+unit*(r+0.5)
        next_inner:=sdl.Vertex{{a.x,a.y},tint,{}}
        next_outer:=sdl.Vertex{{b.x,b.y},clear_tint,{}}
        append(&vertices,middle,inner,next_inner,inner,outer,next_outer,inner,next_outer,next_inner)
        inner,outer=next_inner,next_outer
    }
}

wire :: proc(a,b:Vector2,width:f32,color:Color,dashed:=false) {
    buffer:Curve_Buffer = ---
    stroke_path(wire_points(&buffer,a,b),width,color,dashed)
}
