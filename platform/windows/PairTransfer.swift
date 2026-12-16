// Run with swift. Copy a pair with its shared edits, never the source photos.
// Mac Sidecar.key(for:) hashes the standardized absolute path, not the filename.
import Foundation
import CryptoKit

typealias Object = [String:Any]
let fm=FileManager.default
func require(_ test:Bool,_ reason:String)throws {
    if !test {throw NSError(domain:"FrameMatter",code:1,userInfo:[NSLocalizedDescriptionKey:reason])}
}
func object(_ url:URL)throws ->Object{
    let data=try Data(contentsOf:url)
    try require(data.count<4194304,"JSON too large")
    guard let obj=try JSONSerialization.jsonObject(with:data) as? Object else{throw CocoaError(.fileReadCorruptFile)}
    return obj
}
func sidecar(_ url:URL,_ store:URL)->URL{
    let digest=SHA256.hash(data:Data(url.standardizedFileURL.path.utf8)).prefix(8).map{String(format:"%02x",$0)}.joined()
    return store.appendingPathComponent(url.lastPathComponent+"-"+digest+".spektra.json")
}
func write(_ obj:Object,to url:URL)throws{
    let data=try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys])
    try data.write(to:url,options:.withoutOverwriting)
}
func run()throws{
    let a=CommandLine.arguments
    try require((4...5).contains(a.count)&&["pack","unpack"].contains(a[1]),"swift PairTransfer.swift pack 原半格文件 新半格文件 [Sidecars目录]\nswift PairTransfer.swift unpack 半格文件 原图目录 [Sidecars目录]")
    let src=URL(fileURLWithPath:a[2]).standardizedFileURL
    let target=URL(fileURLWithPath:a[3]).standardizedFileURL
    let store=a.count==5 ? URL(fileURLWithPath:a[4]).standardizedFileURL : fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("SpektraLab/Sidecars")
    var pair=try object(src)
    try require(src.pathExtension=="spektrapair" && (pair["schemaVersion"] as? Int ?? 1)==1 && pair["folder"] is String,"Unknown pair")
    let packing=a[1]=="pack"
    var settings=pair.removeValue(forKey:"frameMatterSettings") as? Object
    if packing{
        try require(target.pathExtension=="spektrapair","Expected .spektrapair")
        let file=sidecar(src,store)
        if fm.fileExists(atPath:file.path){settings=try object(file)}
    }
    var names=[String:String]()
    for key in ["left","right"]{
        guard var hole=pair[key] as? Object else{continue}
        guard let original=hole["path"] as? String,let leaf=original.split(whereSeparator:{$0=="/"||$0=="\\"}).last else{throw CocoaError(.fileReadCorruptFile)}
        let name=String(leaf)
        try require(![".",".."].contains(name) && (names[name.lowercased()] ?? original)==original,"Duplicate or invalid filename")
        names[name.lowercased()]=original
        if !packing{
            let file=target.appendingPathComponent(name)
            let info=try file.resourceValues(forKeys:[.isRegularFileKey])
            try require(info.isRegularFile==true,"Missing photo "+name)
            hole["path"]=file.path
            hole.removeValue(forKey:"meteredEV");hole.removeValue(forKey:"meteredFor")
            pair[key]=hole
        }
    }
    try require(!names.isEmpty,"No frame")
    if var s=settings{
        s.removeValue(forKey:"source")
        if var params=s["params"] as? Object{
            if var d=params["diffusion"] as? Object{
                if packing{d["spatialScale"]=d["scale"] ?? 1}else{d["scale"]=d["spatialScale"] ?? 1}
                params["diffusion"]=d
            }
            // A machine-local third photo is not part of the two-frame transfer.
            params.removeValue(forKey:"doubleExposure")
            s["params"]=params
        }
        settings=s
    }
    if packing{
        pair["frameMatterSettings"]=settings
        try write(pair,to:target)
        print(target.path)
        return
    }
    pair["folder"]=target.path
    let directory=store.appendingPathComponent("Pairs")
    try fm.createDirectory(at:directory,withIntermediateDirectories:true)
    let dest=directory.appendingPathComponent("Half-Frame "+UUID().uuidString+".spektrapair")
    if let s=settings{try write(s,to:sidecar(dest,store))}
    try write(pair,to:dest)
    print(dest.path)
}
do{try run()}catch{FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8));exit(1)}
