import SwiftUI

let blue=Color(nsColor:NSColor(name:nil){appearance in
    appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        ? NSColor(srgbRed:0.47,green:0.63,blue:1,alpha:1)
        : NSColor(srgbRed:0.23,green:0.35,blue:0.85,alpha:1)
})
let subtle=Color.secondary.opacity(0.07)
let card=Color(nsColor:.textBackgroundColor)
let muted=Color.secondary

struct Mark:View {
    var size:CGFloat=36
    var body:some View {
        Image(systemName:"water.waves").font(.system(size:size*0.59,weight:.semibold)).foregroundStyle(.white)
            .frame(width:size,height:size).background(LinearGradient(colors:[Color.blue,blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:size*0.30))
    }
}

// Shared by the navigation rail, list toolbar and detail field actions.
struct CoveIcon:ButtonStyle {
    var active=false
    func makeBody(configuration:Configuration)->some View{
        IconLabel(configuration:configuration,active:active)
    }
    private struct IconLabel:View{
        let configuration:ButtonStyleConfiguration
        let active:Bool
        @State private var hovered=false
        @Environment(\.isEnabled) var enabled
        var body:some View{
            configuration.label.font(.system(size:14,weight:.medium))
                .foregroundStyle(active ? .white: hovered ? blue:Color.primary.opacity(0.73))
                .frame(width:30,height:30)
                .background(active ? blue: hovered ? blue.opacity(0.10):.clear,in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle()).opacity(!enabled ? 0.4:configuration.isPressed ? 0.6:1)
                .onHover{hovered=$0}
        }
    }
}

// Hovering should invalidate only one row, even in a large grouped list.
struct RowSurface:ViewModifier {
    let selected:Bool
    var marked=false
    var corner:CGFloat=9
    @State private var hovered=false
    func body(content:Content)->some View{
        content.background(selected ? blue.opacity(0.13):marked ? blue.opacity(0.07):hovered ? subtle:.clear,
                           in:RoundedRectangle(cornerRadius:corner))
            .onHover{hovered=$0}
            .accessibilityAddTraits(selected ? .isSelected:[])
    }
}
