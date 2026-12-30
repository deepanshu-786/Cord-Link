import SwiftUI

/// All optical distortion, specular edge lighting and pointer response come
/// from macOS's Liquid Glass renderer. No colored tint or recreated blur.
struct GlassLens: ViewModifier {
    let radius:CGFloat
    var interactive=false
    func body(content:Content)->some View {
        if #available(macOS 26.0,*) {
            content.glassEffect(interactive ? .clear.interactive():.clear,in:.rect(cornerRadius:radius))
        } else {
            content.background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:radius))
        }
    }
}
extension View {
    func opticalGlass(radius:CGFloat=18,interactive:Bool=false)->some View {
        modifier(GlassLens(radius:radius,interactive:interactive))
    }
}

/// Pure pointer mapping. Dragging never commits protocol changes mid-gesture.
struct OpticalDrag {
    static func position(initial:Double,delta:Double,step:Double,count:Int)->Double {
        guard step>0,count>1 else{return 0}
        return min(Double(count-1),max(0,initial+delta/step))
    }
    static func target(position:Double,count:Int)->Int {
        guard count>0 else{return 0}
        return min(count-1,max(0,Int(position.rounded())))
    }
    static func toggleResult(initial:Bool,delta:Double,travel:Double)->Bool {
        // A tap still toggles; a real horizontal slide chooses the nearest end.
        if abs(delta)<3 {return !initial}
        return position(initial:initial ? 1:0,delta:delta,step:travel,count:2)>=0.5
    }
}

/// Keep the button's pressed state neutral: the moving lens itself is the
/// visual response. No black pressed overlay, color tint, or opacity pulse.
struct StableGlassPressStyle:ButtonStyle {
    func makeBody(configuration:Configuration)->some View {configuration.label}
}

/// Apple glass is applied to its own foreground content (the selected text).
/// No duplicate copy of that text is drawn beneath the lens. Adjacent labels
/// are suppressed only while covered during the drag, avoiding edge ghosts.
struct OpticalSegments<Value:Hashable>:View {
    let options:[(Value,String)]
    let label:String
    @Binding var selection:Value
    var choose:((Value)->Void)?=nil
    var locked=false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @GestureState private var dragIndex:Double?=nil
    @State private var lastDragEnd:Double = -100
    private var selectedIndex:Int {options.firstIndex(where:{$0.0==selection}) ?? 0}
    private var canInteract:Bool {enabled && !locked}
    private func commit(_ index:Int) {
        guard canInteract,options.indices.contains(index),options[index].0 != selection else{return}
        // The model may start discovery/disable other controls. Do not animate
        // those unrelated state changes along with the glass lens.
        if let choose {choose(options[index].0)} else {selection=options[index].0}
    }
    private func pointerIndex(_ drag:DragGesture.Value,cellWidth:CGFloat,step:CGFloat)->Double {
        let start=Double((drag.startLocation.x-3-cellWidth/2)/step)
        let origin=OpticalDrag.target(position:start,count:options.count)==selectedIndex ? Double(selectedIndex):start
        return OpticalDrag.position(initial:origin,delta:Double(drag.translation.width),step:Double(step),count:options.count)
    }
    var body:some View {
        GeometryReader {proxy in
            let width=max(1,(proxy.size.width-6-2*CGFloat(max(0,options.count-1)))/CGFloat(max(1,options.count)))
            let step=width+2
            let position=dragIndex ?? Double(selectedIndex)
            let emphasized=OpticalDrag.target(position:position,count:options.count)
            let selectedLabel=options.indices.contains(emphasized) ? options[emphasized].1:""
            CordGlassGroup {
                ZStack(alignment:.topLeading) {
                    // A neutral, softly varied track gives the native lens
                    // color/brightness gradients to bend instead of glyphs.
                    Capsule().fill(LinearGradient(stops:[
                        .init(color:Color.primary.opacity(0.12),location:0),
                        .init(color:Color.primary.opacity(0.035),location:0.48),
                        .init(color:Color.primary.opacity(0.11),location:1)
                    ],startPoint:.top,endPoint:.bottom))
                    HStack(spacing:2) {
                        ForEach(options.indices,id:\.self){i in
                            let option=options[i]
                            // Never refract glyphs underneath the selector lens.
                            let covered=abs(Double(i)-position)<0.88
                            Button {
                                guard dragIndex==nil,ProcessInfo.processInfo.systemUptime-lastDragEnd>0.12 else{return}
                                commit(i)
                            } label:{
                                Text(option.1).font(.system(size:12,weight:.regular))
                                    .foregroundStyle(.primary)
                                    .opacity(covered ? 0:1)
                                    .frame(width:width,height:28)
                                    .contentShape(Rectangle())
                            }.buttonStyle(StableGlassPressStyle())
                            .accessibilityLabel(option.1)
                            .accessibilityAddTraits(selectedIndex==i ? .isSelected:[])
                            .disabled(!canInteract)
                        }
                    }.padding(3)
                    // The native material renders the label as foreground,
                    // not as a backdrop for its own refraction.
                    Text(selectedLabel).font(.system(size:12,weight:.semibold))
                        .foregroundStyle(.primary).frame(width:width,height:28)
                        .opticalGlass(radius:14,interactive:true)
                        .position(x:3+width/2+CGFloat(position)*step,y:17)
                        .animation(reduceMotion || dragIndex != nil ? nil:.smooth(duration:0.22),value:selectedIndex)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }.frame(width:proxy.size.width,height:34)
                .overlay{Capsule().strokeBorder(Color.primary.opacity(0.10),lineWidth:0.8).allowsHitTesting(false)}
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance:4,coordinateSpace:.local)
                .updating($dragIndex){drag,state,_ in
                    guard canInteract else{return}
                    state=pointerIndex(drag,cellWidth:width,step:step)
                }
                .onEnded{drag in
                    guard canInteract else{return}
                    lastDragEnd=ProcessInfo.processInfo.systemUptime
                    commit(OpticalDrag.target(position:pointerIndex(drag,cellWidth:width,step:step),count:options.count))
                })
        }
        .frame(height:34)
        .accessibilityElement(children:.contain).accessibilityLabel(label)
    }
}

struct OpticalToggleStyle:ToggleStyle {
    func makeBody(configuration:Configuration)->some View {
        OpticalSwitch(isOn:configuration.$isOn,label:configuration.label)
    }
}
struct OpticalSwitch<Label:View>:View {
    @Binding var isOn:Bool
    let label:Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @GestureState private var draggingPosition:Double?=nil
    private let width:CGFloat=42,height:CGFloat=25,knob:CGFloat=21,inset:CGFloat=2
    private var travel:CGFloat{width-knob-inset*2}
    private var position:Double{draggingPosition ?? (isOn ? 1:0)}
    private func commit(_ new:Bool) {
        guard enabled else{return}
        withAnimation(reduceMotion ? nil:.smooth(duration:0.20)){isOn=new}
    }
    var body:some View {
        HStack(spacing:7) {
            ZStack(alignment:.leading) {
                Capsule().fill(Color.primary.opacity(0.065+0.135*position))
                    .overlay{Capsule().strokeBorder(Color.primary.opacity(0.14),lineWidth:0.8)}
                Circle().fill(.clear).frame(width:knob,height:knob)
                    .opticalGlass(radius:knob/2,interactive:true)
                    .overlay{Circle().strokeBorder(Color.primary.opacity(0.12),lineWidth:0.65)}
                    .offset(x:inset+CGFloat(position)*travel)
            }
            .frame(width:width,height:height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                .updating($draggingPosition){drag,state,_ in
                    guard enabled else{return}
                    state=OpticalDrag.position(initial:isOn ? 1:0,delta:Double(drag.translation.width),step:Double(travel),count:2)
                }
                .onEnded{drag in
                    commit(OpticalDrag.toggleResult(initial:isOn,delta:Double(drag.translation.width),travel:Double(travel)))
                })
            Button{commit(!isOn)}label:{label.foregroundStyle(.primary)}
                .buttonStyle(.plain)
        }
        .accessibilityRepresentation{Toggle(isOn:$isOn){label}.toggleStyle(.switch)}
        .opacity(enabled ? 1:0.55)
    }
}

struct OpticalRange {
    static func fraction(_ value:Double,in range:ClosedRange<Double>)->Double {
        let width=range.upperBound-range.lowerBound
        guard width>0,value.isFinite else{return 0}
        return min(1,max(0,(value-range.lowerBound)/width))
    }
    static func value(_ fraction:Double,in range:ClosedRange<Double>)->Double {
        range.lowerBound+min(1,max(0,fraction))*(range.upperBound-range.lowerBound)
    }
}
/// Standard accessibility slider representation with a native Glass thumb;
/// the track and current-value fill are neutral, regardless of theme.
struct OpticalSlider:View {
    @Binding var value:Double
    let range:ClosedRange<Double>
    let label:String
    @FocusState private var focused:Bool
    @Environment(\.isEnabled) private var enabled
    var body:some View {
        GeometryReader{proxy in
            let knob:CGFloat=24
            let travel=max(1,proxy.size.width-knob)
            let position=CGFloat(OpticalRange.fraction(value,in:range))*travel
            ZStack(alignment:.leading){
                Capsule().fill(Color.primary.opacity(0.10)).frame(height:7)
                    .overlay(alignment:.leading){
                        Capsule().fill(Color.primary.opacity(0.30)).frame(width:max(3,position+knob/2),height:7)
                    }
                Circle().fill(.clear).frame(width:knob,height:knob)
                    .opticalGlass(radius:knob/2,interactive:true)
                    .overlay{Circle().strokeBorder(Color.primary.opacity(0.14),lineWidth:0.7)}
                    .offset(x:position)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged{gesture in
                    guard enabled else{return}
                    value=OpticalRange.value(Double((gesture.location.x-knob/2)/travel),in:range)
                })
        }.frame(height:28)
        .focusable().focused($focused)
        .onMoveCommand{direction in
            let delta=(range.upperBound-range.lowerBound)/50
            if direction == .left || direction == .down {value=max(range.lowerBound,value-delta)}
            if direction == .right || direction == .up {value=min(range.upperBound,value+delta)}
        }
        .accessibilityRepresentation{Slider(value:$value,in:range){Text(label)}}
        .opacity(enabled ? 1:0.55)
    }
}
struct NativeWindowMaterial:ViewModifier {
    func body(content:Content)->some View {
        if #available(macOS 15.0,*) {content.containerBackground(.ultraThinMaterial,for:.window)}
        else {content}
    }
}
