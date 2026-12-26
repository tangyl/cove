import SwiftUI

struct ServerEditor:View {
    @ObservedObject var m:Library
    @Binding var row:Row
    @Binding var server:ServerInfo
    @Binding var auth:String
    @Binding var source:String
    var body:some View{
        Picker("协议",selection:$server.transport){
            ForEach(["SSH","SFTP","RDP","VNC","其他"],id:\.self){Text($0)}
        }.pickerStyle(.segmented).onChange(of:server.transport){_,value in
            server.port=ServerInfo.ports[value] ?? 22
            if !server.terminal && auth=="SSH 密钥"{auth="密码"}
        }
        TextField("主机地址",text:$server.address,prompt:Text("IP 或主机名，不含端口"))
        TextField("端口",value:$server.port,format:.number.grouping(.never))
        Picker("环境",selection:$server.environment){
            ForEach(["生产环境","测试环境","开发环境","家庭设备","其他"],id:\.self){Text($0)}
        }
        TextField("用户名",text:$row.user)
        Picker("认证方式",selection:$auth){
            Text("密码").tag("密码")
            Text("关联账号").tag("关联账号")
            if server.terminal {Text("SSH 密钥").tag("SSH 密钥")}
        }.onChange(of:auth){old,value in
            if old=="关联账号" && value=="密码" && row.secret.hasPrefix("{REF:"){row.secret=""}
        }
        if auth=="密码" {SecureField("登录密码",text:$row.secret)}
        if auth=="关联账号"{
            Picker("密码来源",selection:$source){
                Text("请选择").tag("")
                ForEach(m.rows.filter{!$0.bin && $0.kind=="登录" && !$0.expired}){r in
                    Text(r.label+" · "+m.account(r)).tag(r.id)
                }
            }.onChange(of:source){_,id in
                if row.user.isEmpty,let r=m.rows.first(where:{$0.id==id}){row.user=m.account(r)}
            }
            Text("引用该账号的密码，用户名可单独设置。").font(.caption)
        }
        if auth=="SSH 密钥"{
            Picker("关联密钥",selection:$server.keyID){
                Text("请选择").tag("")
                ForEach(m.rows.filter{!$0.bin && $0.kind=="SSH 密钥"}){r in
                    Text(r.label+(r.tool==nil ? " · 未开启代理授权":"")).tag(r.id)
                }
            }
            Text("连接时需确认加载到系统 ssh-agent，有效期 5 分钟。").font(.caption)
        }
    }
}
