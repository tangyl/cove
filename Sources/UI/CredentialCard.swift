import SwiftUI

struct RevealButton:View{
    @Binding var visible:Bool
    let field:String
    var body:some View{
        let title=(visible ? "隐藏":"查看")+field
        Button{visible.toggle()}label:{Image(systemName:visible ? "eye.slash":"eye")}
            .buttonStyle(CoveIcon()).help(title).accessibilityLabel(title)
    }
}
struct CopyButton:View{
    let m:Library,field:String,value:String
    var body:some View{
        Button{m.copy(value)}label:{Image(systemName:"doc.on.doc")}
            .buttonStyle(CoveIcon()).help("复制"+field).accessibilityLabel("复制"+field).disabled(value.isEmpty)
    }
}
struct MaskedValue:View{
    @ObservedObject var m:Library
    let name,value:String
    @State private var visible=false
    var body:some View{
        HStack(spacing:6){
            VStack(alignment:.leading,spacing:6){
                Text(name).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary).lineLimit(2)
                if value.isEmpty{Text("未填写")}
                else if visible{Text(verbatim:value).font(.body.monospaced()).fixedSize(horizontal:false,vertical:true)}
                else{Text("••••••••••").tracking(2).accessibilityLabel("已隐藏")}
            }
            Spacer(minLength:2)
            RevealButton(visible:$visible,field:name).disabled(value.isEmpty)
            CopyButton(m:m,field:name,value:value)
        }.onChange(of:value){_,_ in visible=false}
        .onChange(of:name){_,_ in visible=false}
        .onChange(of:m.draft){_,_ in visible=false}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)){_ in visible=false}
    }
}

struct CredentialCard:View{
    @ObservedObject var m:Library
    let row:Row
    var body:some View{
        let c=row.api
        VStack(alignment:.leading,spacing:14){
            HStack{
                Label(c.serviceName,systemImage:c.single ? "key":"cloud").font(.headline)
                Spacer()
                Text(c.environment).font(.callout.weight(.medium)).foregroundStyle(c.environment=="生产环境" ? Color.red:blue)
                    .padding(.horizontal,9).padding(.vertical,4).background((c.environment=="生产环境" ? Color.red:blue).opacity(0.09),in:Capsule())
            }
            if !c.account.isEmpty || !c.region.isEmpty{
                Text([c.account,c.region].filter{!$0.isEmpty}.joined(separator:"  ·  ")).foregroundStyle(.secondary)
            }
            if !c.custom{
                if c.pair{Divider();MaskedValue(m:m,name:c.labels[0],value:c.identifier)}
                else if !row.user.isEmpty {HStack{Text(row.user).font(.body.monospaced());Spacer();Button("复制变量名"){m.copy(row.user)}}}
                Divider();MaskedValue(m:m,name:c.single ? "密钥":c.labels[1],value:row.secret)
                if !c.token.isEmpty{Divider();MaskedValue(m:m,name:"Security Token",value:c.token)}
            }
            ForEach(c.fields.indices,id:\.self){i in
                let field=c.fields[i]
                Divider()
                if field.visibleSetting {
                    HStack {
                        VStack(alignment:.leading,spacing:5){
                            Text(field.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(field.value).textSelection(.enabled)
                        }
                        Spacer()
                        CopyButton(m:m,field:field.name,value:field.value)
                    }
                }else{MaskedValue(m:m,name:field.name,value:field.value)}
            }
            if let last=m.activity.issued[row.id]{
                Text("本机最近复制或调用  "+last.formatted()).font(.callout).foregroundStyle(.secondary)
            }
            if let date=c.expires {Text("到期  "+Date(timeIntervalSince1970:Double(date)).formatted())}
            if let date=c.rotate {Text("轮换  "+Date(timeIntervalSince1970:Double(date)).formatted())}
            TimelineView(.periodic(from:.now,by:60)){_ in
                if let warning=m.activity.warning(row){Label(warning,systemImage:"bell.badge.fill").foregroundStyle(.orange)}
            }
        }.padding(.vertical,16)
    }
}
