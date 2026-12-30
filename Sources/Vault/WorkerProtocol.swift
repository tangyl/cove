import AppKit

struct Response:Decodable {
    let rows:[Row], groups:[Folder], version:String
    let blob:Data?,selected:String?
    var migration:MigrationReport?
    var kubeImport:KubeImport?
    var differences:[BackupDifference]?
    var checked:Int?,damaged:Int?
    var plan:MergePlan?
    var revisions:[Revision]?
    var attachment:Data?
    var contents:[String:Data]?
}
struct MetadataChange:Codable{let id,group:String,tags:[String],star:Bool}
struct Mutation:Codable {
    var op:String,row:Row?=nil,newID:String?=nil,parent:String?=nil,name:String?=nil,moves:[String:String]?=nil,metadata:[MetadataChange]?=nil
}
struct Request:Encodable {
    var op:String,password:String,blob:Data?=nil,row:Row?=nil,parent:String?=nil,name:String?=nil,ids:[String]?=nil,moves:[String:String]?=nil,changes:[Mutation]?=nil,other:Data?=nil,choices:[String:String]?=nil,basis:Data?=nil,files:[FileImport]?=nil,contents:[String:Data]?=nil
}
