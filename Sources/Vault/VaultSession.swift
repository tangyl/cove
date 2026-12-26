import AppKit

final class VaultSession:@unchecked Sendable {
    private let proc=Process(),pin=Pipe(),out=Pipe()
    private let serial=NSLock()
    init(_ worker:URL)throws {

        proc.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/node")
        proc.arguments=["--no-global-search-paths","--disable-proto=throw","--permission","--allow-fs-read="+worker.deletingLastPathComponent().path+"/",worker.path,"session"]
        proc.currentDirectoryURL=worker.deletingLastPathComponent()
        proc.environment=["PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8"]
        proc.standardInput=pin;proc.standardOutput=out;proc.standardError=FileHandle.nullDevice
        do {try proc.run()}catch{throw Failure.runtime}
    }
    func close(){if proc.isRunning{proc.terminate()}}
    deinit{close()}
    func request(_ req:Request)throws->Response {
        serial.lock();defer{serial.unlock()}
        guard proc.isRunning else{throw Failure.runtime}
        let guardTask=DispatchWorkItem{[weak self] in self?.close()}
        DispatchQueue.global().asyncAfter(deadline:.now()+120,execute:guardTask)
        defer{guardTask.cancel()}
        var input=try JSONEncoder().encode(req);input.append(10)
        try pin.fileHandleForWriting.write(contentsOf:input)
        let handle=out.fileHandleForReading
        func read(_ count:Int)throws->Data {
            var value=Data()
            while value.count<count {
                guard let piece=try handle.read(upToCount:count-value.count),!piece.isEmpty else{throw Failure.runtime}
                value.append(piece)
            }
            return value
        }
        let count=Int(try read(4).withUnsafeBytes{$0.loadUnaligned(as:UInt32.self)}.littleEndian)
        guard count>0,count<256*1024*1024 else{close();throw Failure.invalid}
        let data=try read(count)
        if count==1 {
            switch data.first{case 2:throw Failure.bad;case 3:throw Failure.verify;case 4:throw Failure.referenced;case 5:throw Failure.unrelated;case 6:throw Failure.vaultSize;case 7:throw Failure.memberPath;default:throw Failure.invalid}
        }
        return try JSONDecoder().decode(Response.self,from:data)
    }
}
