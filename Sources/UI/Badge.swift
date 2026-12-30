import SwiftUI

struct Badge:View {
    let row:Row
    var size:CGFloat=38
    private var initial:String {
        let label = row.label.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let first = label.first(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return String(first).uppercased()
    }
    var body:some View{
        let host=row.host.lowercased()
        let palette:[Color]=[blue,.purple,.teal,.orange,.indigo,.pink]
        let color:Color = switch row.kind{
        case "文件": .teal
        case "安全笔记": .orange
        case "Kubernetes": .blue
        case "SSH 密钥": .indigo
        case "API Key": .purple
        case "服务器": row.server?.tint ?? blue
        default: palette[host.utf8.reduce(0){($0+Int($1))%palette.count}]
        }
        ZStack {
            RoundedRectangle(cornerRadius:size*0.26).fill(row.linked && !row.isServer ? blue:color.opacity(0.12))
            if row.linked && !row.isServer {Image(systemName:"link").foregroundStyle(.white)}
            else if row.isKube {Image(systemName:"hexagon").foregroundStyle(color)}
            else if row.isServer {Image(systemName:"server.rack").foregroundStyle(row.server?.tint ?? blue)}
            else if row.kind=="SSH 密钥"{Image(systemName:"terminal").foregroundStyle(color)}
            else if row.kind=="登录" {
                let glyph=initial
                if glyph.isEmpty { Image(systemName:"globe").foregroundStyle(color) }
                else {
                    Text(verbatim:glyph).fontWeight(.semibold).foregroundStyle(color)
                        .lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth:size*0.76)
                }
            }
            else {Image(systemName:row.isFile ? "folder.fill":row.kind=="安全笔记" ? "note.text":"key").foregroundStyle(color)}
        }.frame(width:size,height:size).font(.system(size:size*0.46))
    }
}
