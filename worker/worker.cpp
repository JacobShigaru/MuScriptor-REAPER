// Worker for DamRsn/muscriptor.cpp @ 8589219cc3b584bce970f95aec2ec4a04e53b280.
#include <muscriptor/muscriptor.hpp>
#include <muscriptor/log.hpp>
#include <algorithm>
#include <atomic>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <locale>
#include <map>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#ifdef _WIN32
#include <windows.h>
#endif
namespace fs = std::filesystem;
static void require(bool ok, const std::string& why) { if (!ok) throw std::runtime_error(why); }
static std::string clean(std::string s) { for (char& c:s) if(c=='\t'||c=='\n'||c=='\r') c=' '; return s; }
static std::string hex(const std::string& s) {
    const char* h="0123456789abcdef"; std::string r; r.reserve(s.size()*2);
    for (unsigned char c:s) { r+=h[c>>4]; r+=h[c&15]; } return r;
}
static std::string unhex(const std::string& s) {
    require(s.size()%2==0,"Invalid state hex"); std::string r;
    auto digit=[](char c)->int { if(c>='0'&&c<='9') return c-'0'; if(c>='a'&&c<='f') return c-'a'+10; throw std::runtime_error("Invalid state hex"); };
    for(std::size_t i=0;i<s.size();i+=2) r+=char(digit(s[i])*16+digit(s[i+1])); return r;
}
// MoveFileEx needs FILE_SHARE_DELETE on the destination. A reader such as
// REAPER's Lua io.open(path,'r') (fopen: share read+write, no delete share)
// makes the replace fail transiently with a sharing violation, so retry briefly
// instead of turning a UI poll into a fatal error.
static bool replaceFile(const fs::path& tmp,const fs::path& path,std::string& why) {
#ifdef _WIN32
    for(int attempt=0;attempt<12;++attempt) {
        if(MoveFileExW(tmp.c_str(),path.c_str(),MOVEFILE_REPLACE_EXISTING|MOVEFILE_WRITE_THROUGH)) return true;
        const DWORD err=GetLastError();
        const bool transient=err==ERROR_ACCESS_DENIED||err==ERROR_SHARING_VIOLATION||err==ERROR_LOCK_VIOLATION||err==ERROR_USER_MAPPED_FILE;
        if(!transient) { why="MoveFileEx failed (WinError "+std::to_string(err)+"): "+path.string(); return false; }
        std::this_thread::sleep_for(std::chrono::milliseconds(8));
    }
    why="destination busy for 100 ms (held open without FILE_SHARE_DELETE): "+path.string();
    return false;
#else
    std::error_code ec; fs::rename(tmp,path,ec);
    if(ec) { why="rename failed: "+ec.message()+": "+path.string(); return false; }
    return true;
#endif
}
// atomicRequired=false never fails just because a reader holds the file: it falls
// back to an in-place rewrite, which only needs write access. Progress reporting
// must never be able to abort a transcription.
static bool writeText(const fs::path& path,const std::string& text,bool atomicRequired,std::string& why) {
    auto tmp=path; tmp += ".tmp";
    { std::ofstream f(tmp,std::ios::binary|std::ios::trunc); f.exceptions(std::ios::badbit|std::ios::failbit); f.write(text.data(),static_cast<std::streamsize>(text.size())); f.flush(); }
    if(replaceFile(tmp,path,why)) return true;
    std::error_code ec; fs::remove(tmp,ec);
    if(atomicRequired) return false;
    std::ofstream f(path,std::ios::binary|std::ios::trunc); f.exceptions(std::ios::badbit|std::ios::failbit); f.write(text.data(),static_cast<std::streamsize>(text.size())); f.flush();
    return true;
}
static void atomicText(const fs::path& path,const std::string& text) {
    std::string why;
    require(writeText(path,text,true,why),"Atomic write failed: "+why);
}
static std::map<std::string,std::string> readState(const fs::path& p) {
    std::ifstream f(p,std::ios::binary); require(bool(f),"Cannot read state.tsv");
    std::map<std::string,std::string> r; std::string line;
    while(std::getline(f,line)) { auto n=line.find('\t'); require(n!=std::string::npos,"Bad state row"); r[line.substr(0,n)]=line.substr(n+1); } return r;
}
// FNV-1a is an identity guard, not a cryptographic security boundary.
static std::uint64_t hashBytes(std::uint64_t h,const char* data,std::size_t n) {
    for(std::size_t i=0;i<n;++i) { h^=static_cast<unsigned char>(data[i]); h*=1099511628211ULL; } return h;
}
static std::string hashFile(const fs::path& p) {
    std::ifstream f(p,std::ios::binary); require(bool(f),"Cannot open input for fingerprint: "+p.string());
    std::uint64_t h=14695981039346656037ULL; char b[65536];
    while(f) { f.read(b,sizeof b); h=hashBytes(h,b,static_cast<std::size_t>(f.gcount())); }
    require(f.eof(),"Fingerprint read failed"); return std::to_string(h);
}
static std::uint32_t u32(const unsigned char* p) { return std::uint32_t(p[0]) | (std::uint32_t(p[1])<<8) | (std::uint32_t(p[2])<<16) | (std::uint32_t(p[3])<<24); }
static unsigned u16(const unsigned char* p) { return unsigned(p[0]) | (unsigned(p[1])<<8); }
static std::vector<float> wav(const fs::path& p) {
    std::ifstream f(p,std::ios::binary); require(bool(f),"Cannot open WAV");
    unsigned char header[12]; f.read(reinterpret_cast<char*>(header),12);
    require(f.gcount()==12 && std::string(reinterpret_cast<char*>(header),4)=="RIFF" && std::string(reinterpret_cast<char*>(header+8),4)=="WAVE","Expected little-endian RIFF/WAVE (RF64 unsupported)");
    bool fmt=false, data=false; std::vector<unsigned char> bytes;
    while(f && !(fmt&&data)) {
        unsigned char ch[8]; f.read(reinterpret_cast<char*>(ch),8); if(f.gcount()==0) break; require(f.gcount()==8,"Truncated WAV chunk");
        std::string id(reinterpret_cast<char*>(ch),4); const std::uint32_t n=u32(ch+4);
        if(id=="fmt ") {
            require(n>=16 && n<=65536,"Invalid WAV fmt chunk"); std::vector<unsigned char> b(n); f.read(reinterpret_cast<char*>(b.data()),n); require(bool(f),"Truncated WAV fmt");
            unsigned format=u16(b.data());
            if(format==0xfffe) {
                const unsigned char guid[16]={3,0,0,0,0,0,16,0,128,0,0,170,0,56,155,113};
                require(n>=40 && u16(b.data()+16)>=22 && u16(b.data()+18)==32 && std::equal(guid,guid+16,b.data()+24),"Expected IEEE float WAV extensible subtype"); format=3;
            }
            require(format==3 && u16(b.data()+2)==1 && u32(b.data()+4)==16000 && u16(b.data()+12)==4 && u16(b.data()+14)==32,"WAV must be mono 16000 Hz float32, not PCM16"); fmt=true;
        } else if(id=="data") {
            require(!data && n%4==0,"Invalid WAV data"); bytes.resize(n); f.read(reinterpret_cast<char*>(bytes.data()),n); require(bool(f),"Truncated WAV data"); data=true;
        } else { f.seekg(n,std::ios::cur); require(bool(f),"Invalid WAV chunk offset"); }
        if(n&1) f.seekg(1,std::ios::cur);
    }
    require(fmt&&data,"WAV fmt/data missing"); std::vector<float> samples(bytes.size()/4);
    for(std::size_t i=0;i<samples.size();++i) { samples[i]=std::bit_cast<float>(u32(bytes.data()+4*i)); require(std::isfinite(samples[i]),"Nonfinite audio sample"); }
    return samples;
}
struct Lock {
    fs::path p;
    explicit Lock(const fs::path& dir):p(dir/"cpp-worker.lock") { require(fs::create_directory(p),"C++ worker lock exists: cpp-worker.lock (remove only after verifying no worker is alive)"); }
    ~Lock() { std::error_code ec; fs::remove(p,ec); }
};
struct Control {
    std::atomic<int> request{0}; std::jthread thread;
    explicit Control(fs::path dir):thread([this,dir](std::stop_token stop) {
        while(!stop.stop_requested()) {
            std::error_code ec;
            if(fs::exists(dir/"cancel.flag",ec)) request.store(2);
            else if(fs::exists(dir/"pause.flag",ec) && request.load()==0) request.store(1);
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        }
    }) {
        if(fs::exists(dir/"cancel.flag")) request.store(2);
        else if(fs::exists(dir/"pause.flag")) request.store(1);
    }
};
int workerMain(int argc,char** argv) {
    std::locale::global(std::locale::classic()); fs::path job; bool ownsJob=false; std::size_t notesCount=0; float progress=0; double finalized=0;
    auto report=[&](const std::string& phase,const std::string& message="") {
        if(job.empty() || !ownsJob) return;
        std::ostringstream s; s<<std::setprecision(17)<<"phase\tprogress\tfinalized_through\tnotes\tmessage\n"<<phase<<'\t'<<progress<<'\t'<<finalized<<'\t'<<notesCount<<'\t'<<clean(message)<<'\n'; std::string why; try { writeText(job/"progress.tsv",s.str(),false,why); } catch(const std::exception& e) { std::cerr<<"[muscriptor WARN] progress snapshot skipped: "<<e.what()<<'\n'; }
    };
    try {
        std::map<std::string,std::string> arg;
        const std::vector<std::string> switches={"--resume","--list-devices","--no-lead-in","--no-silence-gate","--no-prelude","--help"};
        const std::vector<std::string> values={"--audio","--model","--job-dir","--device","--instruments","--threads","--lead-in","--silence-db","--silence-min","--silence-release"};
        for(int i=1;i<argc;++i) { std::string k=argv[i]; require(!arg.contains(k),"Duplicate option: "+k); if(std::find(switches.begin(),switches.end(),k)!=switches.end()) arg[k]="1"; else { require(std::find(values.begin(),values.end(),k)!=values.end(),"Unknown option: "+k); require(i+1<argc,"Missing value: "+k); arg[k]=argv[++i]; } }
        if(arg.contains("--help")) { std::cout<<"muscriptor-worker --list-devices\nmuscriptor-worker --audio INPUT.wav --model MODEL.gguf --job-dir DIR [--device auto|cpu|NAME|vulkan:INDEX] [--instruments acoustic_piano,drums] [--resume] [--threads N] [--lead-in SEC|--no-lead-in] [--silence-db DB] [--silence-min SEC] [--silence-release SEC] [--no-silence-gate] [--no-prelude]\n"; return 0; }
        // Forward the model library's diagnostic context (especially backend
        // initialization/device failures) into the controller's captured log.
        msl::setLogCallback([](msl::LogLevel level, std::string_view message) {
            const char* tag = level == msl::LogLevel::Error ? "ERROR" :
                              level == msl::LogLevel::Warn ? "WARN" : "INFO";
            std::cerr << "[muscriptor " << tag << "] " << message;
            std::cerr.flush();
        }, msl::LogLevel::Info);
        auto devices=msl::availableDevices();
        if(arg.contains("--list-devices")) { std::cout<<"index\tbackend\tname\tintegrated\tmemory_total\n"; for(std::size_t i=0;i<devices.size();++i) { const auto& d=devices[i]; std::cout<<i<<'\t'<<clean(d.backend)<<'\t'<<clean(d.name)<<'\t'<<d.integrated<<'\t'<<d.memory_total<<'\n'; } return 0; }
        require(arg.contains("--audio")&&arg.contains("--model")&&arg.contains("--job-dir"),"--audio, --model and --job-dir required");
        job=fs::u8path(arg.at("--job-dir")); fs::create_directories(job); Lock lock(job); ownsJob=true; Control ctl(job);
        const auto audio=fs::u8path(arg.at("--audio")), model=fs::u8path(arg.at("--model"));
        msl::LoadOptions load; std::string choice=arg.contains("--device")?arg.at("--device"):"auto";
        if(choice!="auto") {
            std::vector<std::size_t> matches;
            for(std::size_t i=0;i<devices.size();++i) if((choice=="cpu"&&devices[i].backend=="CPU") || choice==devices[i].name || (devices[i].backend=="Vulkan"&&choice=="vulkan:"+std::to_string(i))) matches.push_back(i);
            require(matches.size()==1,"Device unavailable or ambiguous; select vulkan:INDEX from --list-devices"); load.device=matches[0];
        }
        msl::TranscribeOptions opt;
        opt.prelude_forcing=!arg.contains("--no-prelude"); opt.lead_in.enabled=!arg.contains("--no-lead-in"); opt.silence_gate.enabled=!arg.contains("--no-silence-gate");
        auto number=[&](const std::string& key)->double { std::size_t used=0; double v=std::stod(arg.at(key),&used); require(used==arg.at(key).size()&&std::isfinite(v),"Invalid number: "+key); return v; };
        if(arg.contains("--threads")) { double v=number("--threads"); require(v>=0&&v<=65536&&v==std::floor(v),"Invalid threads"); opt.n_threads=static_cast<int>(v); }
        if(arg.contains("--lead-in")) opt.lead_in.duration=number("--lead-in");
        if(arg.contains("--silence-db")) opt.silence_gate.threshold_dbfs=static_cast<float>(number("--silence-db"));
        if(arg.contains("--silence-min")) opt.silence_gate.min_duration=number("--silence-min");
        if(arg.contains("--silence-release")) opt.silence_gate.release=number("--silence-release");
        if(arg.contains("--instruments")&&!arg.at("--instruments").empty()) {
            std::istringstream names(arg.at("--instruments")); std::string name;
            while(std::getline(names,name,',')) { bool found=false; for(auto g:msl::allInstrumentGroups()) if(msl::instrumentName(g)==name) { opt.instruments.push_back(g); found=true; break; } require(found,"Unknown instrument: "+name); }
            std::sort(opt.instruments.begin(),opt.instruments.end()); opt.instruments.erase(std::unique(opt.instruments.begin(),opt.instruments.end()),opt.instruments.end());
        }
        auto cancel=[&] { return ctl.request.load()!=0; }; load.should_cancel=cancel; opt.should_cancel=cancel;
        auto cancelledExit=[&] { int why=ctl.request.load(); report(why==2?"cancelled":"paused"); return why==2?21:20; };
        if(cancel()) return cancelledExit();
        report("preparing","Reading WAV and fingerprinting all input/model bytes"); auto samples=wav(audio);
        std::ostringstream identity; identity<<std::setprecision(17)<<"worker-v1/upstream-8589219cc3b584bce970f95aec2ec4a04e53b280/"<<hashFile(audio)<<'/'<<hashFile(model)<<'/'<<opt.prelude_forcing<<'/'<<opt.lead_in.enabled<<'/'<<opt.lead_in.duration<<'/'<<opt.silence_gate.enabled<<'/'<<opt.silence_gate.threshold_dbfs<<'/'<<opt.silence_gate.min_duration<<'/'<<opt.silence_gate.release<<'/'<<opt.n_threads;
        for(auto g:opt.instruments) identity<<'/'<<static_cast<int>(g);
        const std::string fingerprint=identity.str(); std::map<std::string,std::string> state;
        auto notePath=job/"notes.tsv"; std::uintmax_t bytes=0;
        if(arg.contains("--resume")) {
            state=readState(job/"state.tsv"); require(state.at("version")=="1" && unhex(state.at("identity"))==fingerprint,"Inputs, checkpoint, library or options changed");
            bytes=std::stoull(state.at("notes_bytes")); notesCount=std::stoull(state.at("notes")); progress=std::stof(state.at("progress")); finalized=std::stod(state.at("finalized_through"));
            require(fs::file_size(notePath)>=bytes,"Committed notes truncated"); fs::resize_file(notePath,bytes);
            if(state.at("done")=="1") { report("done"); return 0; } opt.resume_from=unhex(state.at("resume_point"));
        } else {
            require(!fs::exists(job/"state.tsv")&&!fs::exists(notePath),"Job already contains output; use --resume or a fresh --job-dir");
            atomicText(notePath,"start\tend\tpitch\tprogram\tis_drum\n"); bytes=fs::file_size(notePath);
        }
        auto commit=[&](const std::string& token,bool done,const std::string& deviceIdentity) {
            std::ostringstream s; s<<std::setprecision(17)<<"version\t1\nidentity\t"<<hex(fingerprint)<<"\ndevice\t"<<hex(deviceIdentity)<<"\nnotes_bytes\t"<<bytes<<"\nnotes\t"<<notesCount<<"\nprogress\t"<<progress<<"\nfinalized_through\t"<<finalized<<"\ndone\t"<<done<<"\nresume_point\t"<<hex(token)<<'\n'; atomicText(job/"state.tsv",s.str());
        };
        // An initial checkpoint also permits pause during load and before the first chunk.
        if(!arg.contains("--resume")) commit("",false,"");
        load.on_progress=[&](float p) { float saved=progress; progress=p; report("loading"); progress=saved; };
        report("loading"); auto transcriber=msl::Transcriber::load(model,load);
        if(!transcriber) { if(transcriber.error()==msl::Error::Cancelled) return cancelledExit(); throw std::runtime_error(std::string(msl::describe(transcriber.error()))); }
        const auto& d=transcriber->device(); const std::string dev=d.backend+"/"+d.name;
        if(!state.empty()&&!unhex(state.at("device")).empty()) require(unhex(state.at("device"))==dev,"Resume device differs from committed job");
        if(!arg.contains("--resume")) commit("",false,dev);
        std::ofstream out(notePath,std::ios::binary|std::ios::app); out.exceptions(std::ios::badbit|std::ios::failbit); out<<std::setprecision(17);
        bool complete=false; report("transcribing",dev);
        auto result=transcriber->transcribe(samples,opt,[&](const msl::TranscriptionUpdate& update) {
            for(const auto& n:update.new_notes) out<<n.onset<<'\t'<<n.offset<<'\t'<<n.pitch<<'\t'<<n.program<<'\t'<<n.is_drum<<'\n';
            out.flush(); bytes=fs::file_size(notePath); notesCount+=update.new_notes.size(); progress=update.progress; finalized=update.finalized_through;
            complete=update.resume_point.empty(); commit(update.resume_point,complete,dev); report(complete?"finishing":"transcribing",dev); return complete || !cancel();
        });
        if(!result) { if(result.error()==msl::Error::Cancelled) return cancelledExit(); throw std::runtime_error(std::string(msl::describe(result.error()))); }
        // Empty audio has no callback, and final progress==1 alone is NOT completion.
        if(!complete) { progress=1; commit("",true,dev); } report("done",dev); return 0;
    } catch(const std::exception& e) { std::cerr<<e.what()<<'\n'; try { report("error",e.what()); } catch(...) {} return 1; }
}
#ifdef _WIN32
int wmain(int argc, wchar_t** wide) {
    std::vector<std::string> storage;
    std::vector<char*> args;
    storage.reserve(argc);
    for (int i=0;i<argc;++i) {
        int n=WideCharToMultiByte(CP_UTF8,0,wide[i],-1,nullptr,0,nullptr,nullptr);
        std::string value(n,'\0');
        WideCharToMultiByte(CP_UTF8,0,wide[i],-1,value.data(),n,nullptr,nullptr);
        value.pop_back(); storage.push_back(std::move(value));
    }
    for(auto& value:storage) args.push_back(value.data());
    return workerMain(argc,args.data());
}
#else
int main(int argc,char** argv) { return workerMain(argc,argv); }
#endif
