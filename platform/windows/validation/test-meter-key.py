"""Exercise the host's real evidence lookup and print-source selection with a deterministic detector.
Uses only a scratch C++ translation unit. No changes to OS or production binary.
"""
import subprocess
import tempfile
from pathlib import Path

host=Path(__file__).resolve().parent.parent/"overlay/engine/host/main.cpp"
src=host.read_text()
begin=src.index("std::map<std::string,std::string> faceCache;")
end=src.index("    if(!evidence.empty())handle=",begin)
sig=src[begin:end]
assert "spk_session* engine_open(" in sig
body=sig[sig.index("#ifdef _WIN32")+len("#ifdef _WIN32"):]
decl=sig[:sig.index("spk_session* engine_open(")]
assignment=next(line.strip().split(";")[0] for line in src.splitlines() if "s->source_key=" in line)
assert src.count(assignment+";")==2
ptr=""
if "std::string* printSource" in sig:
    ptr="std::string* printSource=&output;"+sig[sig.index("    if(printSource)"):sig.index("#ifdef _WIN32")]
    assert src.count("opened, open_ms,&printSource);")==1
    assert src.count("opened, open_ms,&printSource,resident);")==1
    assert "fm_open_resident(resident,evidence.c_str()" in src
    assert "spk_open_with_faces(g.engine,&image,evidence.c_str()" in src
cpp="""
#include <string>
#include <map>
#include <cassert>
#include <iostream>
using namespace std;
struct Session{string source_key;};
namespace cache {string key(const string& x){return x;}}
int hits=0;
string faceEvidence(string frame){++hits;return frame;}
""" + decl + """
string keyOf(string frame,string sourceKey,bool direct=false){
  Session session, *s=&session;
  Session d{sourceKey};
  string output;
""" + ptr + body + assignment.replace("printSource","output")+""";
  return s->source_key;
}
int main(){
 auto a=keyOf("detector1/box1","same");
 assert(keyOf("detector1/box1","same")==a && hits==1);
 faceCache.clear();
 auto b=keyOf("detector2/box1","same");
 faceCache.clear();
 auto c=keyOf("detector2/box2","same");
 assert(a!=b && b!=c && a!=c);
 assert(keyOf("detector2/box2","same")==c && hits==3);
 assert(keyOf("detector2/box2","other")!=c);
 assert(keyOf("detector2/box2","").empty());
 assert(keyOf("","same",true)=="same");
 cout<<"PASS detector / boxes / hit / identity / unkeyed / direct"<<endl;
}
"""
with tempfile.TemporaryDirectory() as folder:
    exe=Path(folder)/"probe"
    subprocess.run(["c++","-std=c++20","-x","c++","-","-o",exe],input=cpp,text=True,check=True)
    subprocess.run([exe],check=True,cwd=folder)
