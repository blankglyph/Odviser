package desktop

import "core:testing"
import sdl "vendor:sdl3"

@test
stroke_joins_share_vertices_at_every_scale :: proc(t:^testing.T) {
    batch:[dynamic]sdl.Vertex
    defer delete(batch)
    tint:=Color{255,235,75,128}
    buffer:Curve_Buffer = ---
    for scale in ([3]f32{1,1.5,2}) {
        for curve in ([][4]Vector2{
            {{0,0},{80,0},{-20,240},{60,240}},
            {{100,0},{220,0},{220,60},{100,60}},
            {{300,0},{300,0},{0,300},{0,300}},
            {{0,0},{0,0},{0,200},{140,200}},
        }) {
            points:=cubic_points(&buffer,curve[0],curve[1],curve[2],curve[3],scale)
            testing.expect(t,points[0]==curve[0] && points[len(points)-1]==curve[3])
            for k in 0..=100 {
                p:=cubic_point(curve[0],curve[1],curve[2],curve[3],f32(k)/100)
                testing.expect(t,path_distance(points,p)*scale<=0.201)
            }
            for width in ([3]f32{1.5,4,7}) {
                clear(&batch)
                stroke_mesh(&batch,points,width,tint,false,scale)
                if !testing.expect(t,len(batch)==18*(len(points)-1)) { return }
                testing.expect(t,batch[0].color.a==0 && batch[1].color.a==f32(tint.a)/255)
                // Each band ends with the exact positions and alpha of the next band's start.
                for span in 1..<len(points)-1 {
                    for band in 0..<3 {
                        i:=span*18+band*6
                        testing.expect(t,batch[i-18+5]==batch[i] && batch[i-18+2]==batch[i+1])
                    }
                }
            }
        }
    }
}

@test
stroke_handles_dashes_duplicates_and_reversals :: proc(t:^testing.T) {
    batch:[dynamic]sdl.Vertex
    defer delete(batch)
    tint:=Color{108,198,174,150}
    stroke_mesh(&batch,{{1,1},{1,1}},3,tint,false,1)
    testing.expect(t,len(batch)==0)
    stroke_mesh(&batch,{{0,0},{4,0},{4,0},{4,16}},3,tint,true,1)
    // The seven-unit first dash crosses the corner. The next starts after five more units.
    if !testing.expect(t,len(batch)==54) { return }
    testing.expect(t,batch[5]==batch[18] && batch[2]==batch[19])
    testing.expect(t,(batch[18+8].position.y+batch[18+11].position.y)/2==3)
    testing.expect(t,(batch[36+6].position.y+batch[36+7].position.y)/2==8)
    clear(&batch)
    stroke_mesh(&batch,{{0,0},{10,0},{0,0}},4,tint,false,2)
    if !testing.expect(t,len(batch)==36) { return }
    for vertex in batch { testing.expect(t,vertex.position.x>=0 && vertex.position.x<=20 && abs(vertex.position.y)<=4.5) }
}

@test
arrow_caps_meet_the_straight_run_and_head_at_fractional_zoom :: proc(t:^testing.T) {
    tint:=Color{255,235,75,255}
    buffer:Curve_Buffer = ---
    straight,curve:[dynamic]sdl.Vertex
    defer delete(straight); defer delete(curve)
    for scale in ([3]f32{1,1.5,2}) {
        for zoom in ([6]f32{0.43,0.69,0.91,1.125,1.47,2.23}) {
            for direction in ([4]Vector2{{1,0},{-1,0},{0,1},{0,-1}}) {
                normal:=Vector2{-direction.y,direction.x}
                start:=Vector2{143.31,97.58}*zoom
                base:=start+(direction*38+normal*173)*zoom
                bend:=direction*18*zoom
                points:=cubic_points(&buffer,start,start+bend,base-bend,base,scale)
                width:=max(f32(1.5),2*zoom)+2
                clear(&straight); clear(&curve)
                stroke_mesh(&straight,{start-direction*6*zoom,start},width,tint,false,scale)
                stroke_mesh(&curve,points,width,tint,false,scale,normal,normal)
                if !testing.expect(t,len(straight)==18 && len(curve)>=18) { return }
                last:=len(curve)-18
                for band in 0..<3 {
                    i:=band*6
                    // Every solid and feathered edge matches the preceding straight stroke.
                    testing.expect(t,straight[i+5]==curve[i] && straight[i+2]==curve[i+1])
                    for vertex in ([2]sdl.Vertex{curve[last+i+5],curve[last+i+2]}) {
                        delta:=Vector2{vertex.position.x,vertex.position.y}-base*scale
                        testing.expect(t,delta.x*direction.x+delta.y*direction.y==0)
                    }
                }
            }
        }
    }
}

@test
arrowheads_feather_each_side_and_preserve_the_shaft_join :: proc(t:^testing.T) {
    batch:[dynamic]sdl.Vertex
    defer delete(batch)
    color:=Color{119,166,232,150}
    base:=Vector2{120.25,135.73}
    for scale in ([3]f32{1,1.5,2}) {
        for head in ([6]f32{3,4,5,8.31,14.7,22}) {
            for direction in ([4]Vector2{{1,0},{-1,0},{0,1},{0,-1}}) {
                clear(&batch)
                tip:=base+direction*head
                arrowhead_mesh(&batch,base,tip,direction,head*0.52,3.5,color,scale)
                if !testing.expect(t,len(batch)==36) { return }
                for side,i in ([2]f32{-1,1}) {
                    half:=batch[i*18:][:18]
                    // Project the feather onto the perpendicular to the sloping edge.
                    normal:=Vector2{-direction.y,direction.x}*side
                    edge:=direction*0.52+normal
                    edge/=distance({},edge)
                    for pair in ([2][2]int{{6,7},{11,8}}) {
                        inner,outer:=half[pair[0]],half[pair[1]]
                        testing.expect(t,inner.color.a==f32(color.a)/255 && outer.color.a==0)
                        dx:=outer.position.x-inner.position.x
                        dy:=outer.position.y-inner.position.y
                        testing.expect(t,abs(dx*edge.x+dy*edge.y-1)<0.001)
                    }
                    testing.expect(t,half[0].color.a==f32(color.a)/255 && half[1].color.a==half[0].color.a)
                    testing.expect(t,half[0].position.x==base.x*scale && half[0].position.y==base.y*scale)
                    testing.expect(t,half[13].color.a==0 && half[14].color.a==0)
                }
            }
        }
    }
}
