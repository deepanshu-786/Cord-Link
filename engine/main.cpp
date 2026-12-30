#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <climits>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>
#include <poll.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
namespace fs=std::filesystem;
using namespace std::chrono;
static volatile sig_atomic_t cancelled=0;
void stop(int){cancelled=1;}
std::string j(const std::string& s){
 std::string a="\"";char b[7];
 for(unsigned char c:s){if(c=='"'||c=='\\'){a+='\\';a+=(char)c;}else if(c<32){std::snprintf(b,sizeof b,"\\u%04x",c);a+=b;}else a+=(char)c;}
 return a+"\"";
}
void line(const std::string&s){std::cout<<s<<std::endl;}
void check(bool ok,const std::string&msg){if(!ok)throw std::runtime_error(msg);}
void checkcancel(){check(!cancelled,"Cancelled");}
struct Result{int code;std::string out;};
std::string adb(){const char* e=std::getenv("CORD_LINK_ADB");if(e&&*e){fs::path p(e);check(p.is_absolute()&&access(p.c_str(),X_OK)==0,"Invalid ADB path");return e;}
 for(auto p:{"/opt/homebrew/bin/adb","/usr/local/bin/adb","/usr/bin/adb"})if(access(p,X_OK)==0)return p;
 const char* home=std::getenv("HOME");if(home){fs::path p=fs::path(home)/"Library/Android/sdk/platform-tools/adb";if(access(p.c_str(),X_OK)==0)return p;}
 throw std::runtime_error("ADB not found. Install Google's Android SDK Platform-Tools or select its adb executable.");
}
std::string quote(const std::string&s){std::string q="'";for(char c:s)q+=c=='\''?"'\\''":std::string(1,c);return q+"'";}
bool safe_serial(const std::string&s){return !s.empty()&&s.size()<=256&&s.find_first_of("\r\n\t:")==std::string::npos&&s.find('\0')==std::string::npos&&s[0]!='-'&&s.rfind("emulator-",0)!=0&&s.find("._tcp")==std::string::npos;}
// ADB is always explicitly device-scoped. Disallow system/mutable private data access.
std::string android_path(const std::string&s){
 check(s=="/sdcard"||s.rfind("/sdcard/",0)==0,"Only Android shared storage (/sdcard) is permitted");
 fs::path p(s);for(const auto& x:p)check(x!=".."&&x!=".","Invalid path component");
 check(s.find('\0')==std::string::npos,"Invalid path");
 auto normalized=p.lexically_normal().string();
 // std::filesystem preserves the trailing separator. A root alias such as
 // /sdcard/ must be subject to exactly the same root protection as /sdcard.
 while(normalized.size()>1&&normalized.back()=='/')normalized.pop_back();
 return normalized;
}
std::string child_path(const std::string& root,const std::string& name){
 check(!name.empty()&&name!="."&&name!=".."&&name.find('/')==std::string::npos&&name.find('\0')==std::string::npos,"Invalid file name");
 return root+(root.back()=='/'?"":"/")+name;
}
// /sdcard itself is commonly an Android symlink to shared storage, so
// permit that root alias only. Check each deeper path component (including
// nonexistent targets, so dangling links cannot masquerade as new names).
// This blocks static symlink escapes. It is not protection against a device
// process racing these path checks with concurrent path replacement.
std::string android_path_guard(const std::string& path){
 auto normalized=android_path(path);
 std::string prefix="/sdcard", checks;
 size_t from=prefix.size();
 while(from<normalized.size()){
  size_t to=normalized.find('/',from+1);
  if(to==std::string::npos)to=normalized.size();
  prefix=normalized.substr(0,to);
  checks+="if [ -L "+quote(prefix)+" ]; then echo 'Symbolic-link path components are not supported' >&2; exit 1; fi; ";
  from=to;
 }
 return checks;
}
long long bytes(const fs::path&p){std::error_code e;auto n=fs::file_size(p,e);return e?-1:(long long)n;}
void progress(long long n,long long total){line("{\"event\":\"progress\",\"bytes\":"+std::to_string(n)+",\"total\":"+std::to_string(total)+"}");}
// No overall duration limit for multi-GB transfers: only a long period
// without actual observed payload byte growth is treated as a stall. The
// override is useful for controlled fixture tests and slow-device tuning.
int transfer_idle_timeout(){
 const char* value=std::getenv("CORD_LINK_ADB_IDLE_SECONDS");
 if(value&&*value){
  char* end=nullptr;errno=0;long n=std::strtol(value,&end,10);
  if(errno==0&&end&&*end=='\0'&&n>=1&&n<=3600)return int(n);
 }
 return 300;
}
Result run(const std::vector<std::string>&args,int timeout_s=120,const fs::path& watch={},long long total=-1,const std::function<long long()>& probe={}){
 checkcancel();int f[2];check(pipe(f)==0,"Cannot open process pipe");
 std::vector<char*> av;for(const auto&a:args)av.push_back(const_cast<char*>(a.c_str()));av.push_back(nullptr);
 pid_t pid=fork();if(pid<0){close(f[0]);close(f[1]);throw std::runtime_error("Cannot launch transport");}
 if(pid==0){close(f[0]);dup2(f[1],STDOUT_FILENO);dup2(f[1],STDERR_FILENO);close(f[1]);execv(av[0],av.data());_exit(127);}
 close(f[1]);
 std::string output;bool reaped=false,aborted=false,eof=false;int status=0;
 auto start=steady_clock::now(),last=start,abort_time=start,last_advance=start;
 const int idle_s=(!watch.empty()||probe)?transfer_idle_timeout():0;
 long long high_water=-1;
 std::string abort_reason;
 // Never signal an already-reaped PID (the OS could assign it elsewhere).
 auto terminate_child=[&]{
  if(!reaped){kill(pid,SIGKILL);while(waitpid(pid,&status,0)<0&&errno==EINTR){}reaped=true;}
 };
 auto drain_available=[&]{
  char buf[16384];
  for(;;){
   auto n=read(f[0],buf,sizeof buf);
   if(n>0){check(output.size()+size_t(n)<=32*1024*1024,"Transport output exceeds 32 MiB");output.append(buf,n);}
   else if(n==0){eof=true;break;}
   else if(errno==EINTR){continue;}
   else if(errno==EAGAIN||errno==EWOULDBLOCK){break;}
   else {throw std::runtime_error("Cannot read transport output");}
  }
 };
 try{
  int flags=fcntl(f[0],F_GETFL);
  check(flags>=0&&fcntl(f[0],F_SETFL,flags|O_NONBLOCK)==0,"Cannot configure transport pipe");
  while(!reaped){
   auto now=steady_clock::now();
   if(!aborted&&(cancelled||(timeout_s>0&&now-start>=seconds(timeout_s)))){
    kill(pid,SIGTERM);aborted=true;abort_time=now;abort_reason=cancelled?"Cancelled":"Transport timed out";
   }
   if(aborted&&now-abort_time>seconds(2))kill(pid,SIGKILL);
   if(!eof){pollfd pfd{f[0],POLLIN|POLLHUP,0};auto n=poll(&pfd,1,100);check(n>=0||errno==EINTR,"Transport pipe poll failed");drain_available();}
   else {poll(nullptr,0,100);}
   auto p=waitpid(pid,&status,WNOHANG);
   if(p==pid){
    reaped=true;
    // The caller waits for this exact transport process, not an ADB server
    // or descendant that may have inherited the pipe. Drain all committed
    // output once more after waitpid; never wait indefinitely for its EOF.
    if(!eof)drain_available();
    break;
   }
   if(p<0&&errno!=EINTR){reaped=true;throw std::runtime_error("Cannot reap transport process");}
   if(!aborted&&(!watch.empty()||probe)&&steady_clock::now()-last>=milliseconds(probe?500:200)){
    auto v=probe?probe():bytes(watch);
    last=steady_clock::now();
    if(v>=0){
     progress(std::min(v,total),total);
     if(v>high_water){high_water=v;last_advance=last;}
     // If the device refuses/congests the metadata probe, the rate is
     // unknown, not proven stalled. Only a successful unchanged sample
     // may trigger this watchdog. The Cancel control remains available.
     else if(idle_s>0&&last-last_advance>=seconds(idle_s)){
      // Ensure the transport didn't finish while a slow probe was in flight.
      auto finished=waitpid(pid,&status,WNOHANG);
      if(finished==pid){reaped=true;if(!eof)drain_available();break;}
      if(finished<0&&errno!=EINTR){reaped=true;throw std::runtime_error("Cannot reap transport process");}
      if(finished==0){
       kill(pid,SIGTERM);aborted=true;abort_time=last;
       abort_reason="Transfer stalled: no observed byte progress for "+std::to_string(idle_s)+" seconds";
      }
     }
    }
   }
  }
 }catch(...){terminate_child();close(f[0]);throw;}
 close(f[0]);if(aborted)throw std::runtime_error(cancelled?"Cancelled":abort_reason);
 return {WIFEXITED(status)?WEXITSTATUS(status):128,output};
}
Result adbrun(const std::string&serial,std::vector<std::string> tail,int timeout=120,const fs::path&watch={},long long total=-1,const std::function<long long()>& probe={}){
 check(safe_serial(serial),"Invalid device serial");std::vector<std::string>a{adb(),"-s",serial};a.insert(a.end(),tail.begin(),tail.end());return run(a,timeout,watch,total,probe);
}
std::string shell(const std::string& serial,const std::string&script,int timeout=45){auto r=adbrun(serial,{"shell","-T",script},timeout);check(r.code==0,"Android command failed: "+r.out.substr(0,512));return r.out;}
std::vector<std::string> splitnul(const std::string&s){std::vector<std::string>v;size_t i=0;while(i<s.size()){auto k=s.find('\0',i);check(k!=std::string::npos,"Malformed Android listing");v.push_back(s.substr(i,k-i));i=k+1;}return v;}
long long number(const std::string&s){size_t i;auto n=std::stoll(s,&i);check(i==s.size(),"Malformed size");return n;}
std::string item(const std::string& name,const std::string& path,bool dir,long long size){return "{\"name\":"+j(name)+",\"path\":"+j(path)+",\"directory\":"+(dir?"true":"false")+",\"size\":"+std::to_string(size)+"}";}
void devices(){
 auto r=run({adb(),"devices","-l"},15);check(r.code==0,r.out);std::istringstream in(r.out);std::string row;bool first=true;
 std::string arr="[";while(std::getline(in,row)){std::istringstream ss(row);std::string id,state;ss>>id>>state;if(state!="device"&&state!="unauthorized"&&state!="offline"&&state!="no")continue;
 // Explicit USB-only: adb -l reports a USB transport field for physical devices.
 if(row.find(" usb:")==std::string::npos&&state=="device")continue;
 if(id.find(':')!=std::string::npos||id.rfind("emulator-",0)==0)continue;
 std::string model=id,a;while(ss>>a)if(a.rfind("model:",0)==0)model=a.substr(6);std::replace(model.begin(),model.end(),'_',' ');
 if(!first){arr+=",";}first=false;arr+="{\"serial\":"+j(id)+",\"name\":"+j(model)+",\"status\":"+j(state)+",\"transport\":\"ADB\"}";}
 line("{\"event\":\"result\",\"devices\":"+arr+"]}");
}
void require_usb(const std::string&s){auto r=adbrun(s,{"get-devpath"},10);check(r.code==0&&r.out.rfind("usb:",0)==0,"Android is not connected through USB.");}
void adb_list(const std::string&s,const std::string&p){
 require_usb(s);
 auto root=android_path(p);
 // No parsing human-oriented ls. NUL-separated type, size and name. Includes dotfiles, excludes links.
 std::string script=android_path_guard(root)+"cd "+quote(root)+" || exit 1; for x in ./* ./.[!.]* ./..?*; do [ -e \"$x\" ] || continue; [ -L \"$x\" ] && continue; if [ -d \"$x\" ]; then printf 'd\\0%s\\0%s\\0' 0 \"${x#./}\"; elif [ -f \"$x\" ]; then n=$(stat -c %s \"$x\") || exit 2; printf 'f\\0%s\\0%s\\0' \"$n\" \"${x#./}\"; fi; done";
 auto fields=splitnul(shell(s,script));check(fields.size()%3==0,"Malformed Android listing");std::string a="[";
 for(size_t i=0;i<fields.size();i+=3){if(i)a+=",";a+=item(fields[i+2],child_path(root,fields[i+2]),fields[i]=="d",number(fields[i+1]));}
 line("{\"event\":\"result\",\"items\":"+a+"]}");
}
fs::path temp_for(const fs::path& dest){
 fs::path base=dest.parent_path();if(base.empty())base=".";
 std::string name=(base/".cord-link-XXXXXX").string();std::vector<char>v(name.begin(),name.end());v.push_back(0);
 int fd=mkstemp(v.data());check(fd>=0,"Cannot create staging file");close(fd);return v.data();
}
void commit_temp(const fs::path&tmp,const fs::path&dest){
 checkcancel();
#ifdef __APPLE__
 if(renamex_np(tmp.c_str(),dest.c_str(),RENAME_EXCL)==0)return;
 if(errno!=ENOTSUP&&errno!=EINVAL)throw std::runtime_error("Destination unavailable or already exists");
#endif
 check(link(tmp.c_str(),dest.c_str())==0,"Destination exists or filesystem lacks safe exclusive commit");
 std::error_code ec;fs::remove(tmp,ec);
}
struct Cleanup{fs::path p;~Cleanup(){if(!p.empty()){std::error_code ec;fs::remove(p,ec);}}};
void finish(long long n,steady_clock::time_point start){auto seconds=duration<double>(steady_clock::now()-start).count();line("{\"event\":\"result\",\"bytes\":"+std::to_string(n)+",\"seconds\":"+std::to_string(seconds)+",\"bytesPerSecond\":"+std::to_string(seconds>0?n/seconds:0)+"}");}
// Optional end-to-end verification before the final atomic commit.
bool verify_requested(){const char* v=std::getenv("CORD_LINK_VERIFY_SHA256");return v&&std::string(v)=="1";}
std::string hash_value(const std::string& output){
 size_t start=output.size()&&output.front()=='\\'?1:0;
 check(output.size()>=start+65,"Invalid SHA-256 response");
 auto value=output.substr(start,64);
 check(std::all_of(value.begin(),value.end(),[](char c){return (c>='0'&&c<='9')||(c>='a'&&c<='f');}),"Invalid SHA-256 response");
 check(output[start+64]==' '||output[start+64]=='\t',"Invalid SHA-256 response");
 return value;
}
std::string local_hash(const fs::path& path){
#ifdef __APPLE__
 auto r=run({"/usr/bin/shasum","-a","256",path.string()},0);
#else
 auto r=run({"/usr/bin/sha256sum",path.string()},0);
#endif
 check(r.code==0,"Cannot hash local file");return hash_value(r.out);
}
std::string remote_hash(const std::string& serial,const std::string& path){
 return hash_value(shell(serial,android_path_guard(path)+"sha256sum "+quote(path),0));
}
void adb_pull(const std::string&s,const std::string&src,const fs::path&dest){
 require_usb(s);const auto p=android_path(src);check(!fs::exists(dest),"Destination exists; choose a different name");
 auto count=shell(s,android_path_guard(p)+"[ -f "+quote(p)+" ] && [ ! -L "+quote(p)+" ] && stat -c %s "+quote(p));
 while(!count.empty()&&(count.back()=='\n'||count.back()=='\r'))count.pop_back();
 auto expected=number(count);check(expected>=0,"Invalid download size");
 auto tmp=temp_for(dest);Cleanup c{tmp};auto start=steady_clock::now();
 auto r=adbrun(s,{"pull","-Z",p,tmp.string()},0,tmp,expected);
 check(r.code==0,"ADB download failed: "+r.out.substr(0,512));check(bytes(tmp)==expected,"Downloaded size mismatch");
 int fd=open(tmp.c_str(),O_RDONLY);check(fd>=0,"Cannot open staged file");int fr=fsync(fd);close(fd);check(fr==0,"Cannot flush staged file");
 if(verify_requested()) check(local_hash(tmp)==remote_hash(s,p),"SHA-256 mismatch; no final file written");
 commit_temp(tmp,dest);finish(expected,start);
}
void adb_push(const std::string&s,const fs::path&src,const std::string&dest){
 require_usb(s);check(fs::is_regular_file(src)&&!fs::is_symlink(src),"Only regular files can be uploaded");auto expected=bytes(src);check(expected>=0,"Cannot read source size");
 auto p=android_path(dest);auto slash=p.find_last_of('/');check(slash>0,"Invalid destination");auto parent=p.substr(0,slash);
 // Create a fresh randomized staging directory atomically on Android; never overwrite final destination.
 std::string dir=shell(s,android_path_guard(p)+"[ ! -e "+quote(p)+" ] && mktemp -d "+quote(parent+"/.cord-link-XXXXXX"));
 while(!dir.empty()&&(dir.back()=='\n'||dir.back()=='\r'))dir.pop_back();
 auto stage_prefix=parent+"/.cord-link-";
 check(dir.rfind(stage_prefix,0)==0&&dir.size()==stage_prefix.size()+6&&
       std::all_of(dir.begin()+stage_prefix.size(),dir.end(),[](char c){return (c>='0'&&c<='9')||(c>='A'&&c<='Z')||(c>='a'&&c<='z');}),
       "Unexpected Android staging path");
 std::string tmp=dir+"/payload";auto start=steady_clock::now();
 try{
  progress(0,expected);
  auto probe=[&]()->long long {
   try {auto v=shell(s,android_path_guard(tmp)+"[ -f "+quote(tmp)+" ] && stat -c %s "+quote(tmp),3);
    while(!v.empty()&&(v.back()=='\n'||v.back()=='\r'))v.pop_back();
    return number(v);}
   catch(...){return -1;}
  };
  auto r=adbrun(s,{"push","-Z",src.string(),tmp},0,{},expected,probe);
  check(r.code==0,"ADB upload failed: "+r.out.substr(0,512));
  auto n=shell(s,android_path_guard(tmp)+"stat -c %s "+quote(tmp));while(!n.empty()&&(n.back()=='\n'||n.back()=='\r'))n.pop_back();check(number(n)==expected,"Uploaded size mismatch");
  if(verify_requested()) check(local_hash(src)==remote_hash(s,tmp),"SHA-256 mismatch; no final file written");
  checkcancel();
  // mv -n may return success without renaming; verify staging was actually removed.
  shell(s,android_path_guard(p)+android_path_guard(tmp)+"[ ! -e "+quote(p)+" ] && mv -n "+quote(tmp)+" "+quote(p)+" && [ ! -e "+quote(tmp)+" ] && rmdir "+quote(dir));
  progress(expected,expected);finish(expected,start);
 }catch(...){
  // Clean ONLY the exact staging object created above, never recurse over any user directory.
  if(!cancelled){try{shell(s,android_path_guard(tmp)+"rm -f "+quote(tmp)+"; rmdir "+quote(dir),5);}catch(...){}}
  throw;
 }
}
void adb_mkdir(const std::string&s,const std::string&parent,const std::string&name){
 require_usb(s);auto p=child_path(android_path(parent),name);shell(s,android_path_guard(p)+"mkdir "+quote(p));line("{\"event\":\"result\",\"path\":"+j(p)+"}");
}
void adb_rename(const std::string&s,const std::string&src,const std::string&name){
 require_usb(s);auto p=android_path(src);check(p!="/sdcard","Cannot rename storage root");auto slash=p.find_last_of('/');auto target=child_path(p.substr(0,slash),name);
 check(p!=target,"New name is unchanged");
 shell(s,android_path_guard(p)+android_path_guard(target)+"[ ! -e "+quote(target)+" ] && [ ! -L "+quote(p)+" ] && mv -n "+quote(p)+" "+quote(target)+" && [ ! -e "+quote(p)+" ]");
 line("{\"event\":\"result\"}");
}
void adb_storage(const std::string&s,const std::string&p){
 require_usb(s);auto path=android_path(p);auto raw=shell(s,android_path_guard(path)+"df -k "+quote(path));
 std::istringstream lines(raw);std::string linebuf;long long cap=-1,avail=-1;
 while(std::getline(lines,linebuf)){std::istringstream row(linebuf);std::string fsname;
  long long c,u,a;if(row>>fsname>>c>>u>>a&&c>=0&&a>=0&&c<=LLONG_MAX/1024&&a<=LLONG_MAX/1024){cap=c;avail=a;}}
 check(cap>=0&&avail>=0,"Storage capacity unavailable");
 line("{\"event\":\"result\",\"capacity\":"+std::to_string(cap*1024)+",\"available\":"+std::to_string(avail*1024)+"}");
}
void adb_remove_empty(const std::string&s,const std::string&src,bool dir){
 require_usb(s);auto p=android_path(src);check(p!="/sdcard","Cannot remove storage root");
 // Never recurse; only exact regular files or empty folders.
 std::string test=dir?"[ -d ":"[ -f ";
 shell(s,android_path_guard(p)+test+quote(p)+" ] && [ ! -L "+quote(p)+" ] && "+(dir?"rmdir ":"rm ")+quote(p));
 line("{\"event\":\"result\"}");
}
bool contained(const fs::path&root,const fs::path&v){auto r=fs::canonical(root);auto p=fs::weakly_canonical(v);auto a=r.begin(),b=p.begin();for(;a!=r.end();++a,++b)if(b==p.end()||*a!=*b)return false;return true;}
fs::path inside(const fs::path&root,const fs::path&p){check(root.is_absolute()&&p.is_absolute()&&fs::is_directory(root),"Choose an existing volume folder");check(contained(root,p),"Path escapes selected folder");check(!fs::is_symlink(p),"Symbolic links are not followed");return p;}
void local_list(const fs::path&root,const fs::path&path){
 auto v=inside(root,path);std::vector<std::string>items;
 for(auto&e:fs::directory_iterator(v)){if(e.is_symlink())continue;if(e.is_directory()||e.is_regular_file())items.push_back(item(e.path().filename().string(),e.path().string(),e.is_directory(),e.is_directory()?0:bytes(e.path())));}
 std::string a="[";for(auto&x:items){if(a.size()>1)a+=",";a+=x;}line("{\"event\":\"result\",\"items\":"+a+"]}");
}
void copy_transaction(const fs::path&src,const fs::path&dest){
 check(fs::is_regular_file(src)&&!fs::is_symlink(src),"Only regular files are copied");check(!fs::exists(dest),"Destination exists; choose a different name");
 auto total=bytes(src);auto tmp=temp_for(dest);Cleanup c{tmp};int in=open(src.c_str(),O_RDONLY|O_NOFOLLOW),out=open(tmp.c_str(),O_WRONLY|O_TRUNC);if(in<0||out<0){if(in>=0)close(in);if(out>=0)close(out);throw std::runtime_error("Cannot open copy files");}
 auto start=steady_clock::now(),last=start;long long n=0;std::vector<char> buf(4*1024*1024);
 try{for(;;){checkcancel();ssize_t r=read(in,buf.data(),buf.size());if(r<0&&errno==EINTR)continue;check(r>=0,"Read failed");if(r==0)break;ssize_t i=0;while(i<r){auto w=write(out,buf.data()+i,r-i);if(w<0&&errno==EINTR)continue;check(w>0,"Write failed");i+=w;}n+=r;if(steady_clock::now()-last>=milliseconds(200)){progress(n,total);last=steady_clock::now();}}
 check(n==total&&bytes(src)==total,"Source changed or incomplete copy");check(fsync(out)==0,"Flush failed");
 }catch(...){close(in);close(out);throw;}close(in);close(out);commit_temp(tmp,dest);finish(n,start);
}
#ifndef CORD_ENGINE_LIBRARY
int main(int argc,char**argv){signal(SIGTERM,stop);signal(SIGINT,stop);try{
 check(argc>=2,"Usage: cord-engine devices | adb-list SERIAL PATH | adb-pull SERIAL SOURCE TARGET | adb-push SERIAL SOURCE TARGET | volume-list ROOT PATH | volume-pull ROOT SOURCE TARGET | volume-push ROOT SOURCE TARGET");
 std::string c=argv[1];
 if(c=="devices"&&argc==2)devices();
 else if(c=="adb-list"&&argc==4)adb_list(argv[2],argv[3]);
 else if(c=="adb-pull"&&argc==5)adb_pull(argv[2],argv[3],argv[4]);
 else if(c=="adb-push"&&argc==5)adb_push(argv[2],argv[3],argv[4]);
 else if(c=="adb-mkdir"&&argc==5)adb_mkdir(argv[2],argv[3],argv[4]);
 else if(c=="adb-rename"&&argc==5)adb_rename(argv[2],argv[3],argv[4]);
 else if(c=="adb-storage"&&argc==4)adb_storage(argv[2],argv[3]);
 else if(c=="adb-remove"&&argc==5)adb_remove_empty(argv[2],argv[3],std::string(argv[4])=="folder");
 else if(c=="volume-list"&&argc==4)local_list(argv[2],argv[3]);
 else if(c=="volume-pull"&&argc==5)copy_transaction(inside(argv[2],argv[3]),argv[4]);
 else if(c=="volume-push"&&argc==5)copy_transaction(argv[3],inside(argv[2],argv[4]));
 else throw std::runtime_error("Wrong arguments");
 return 0;
 }catch(const std::exception&e){line("{\"event\":\"error\",\"message\":"+j(e.what())+"}");return cancelled?130:1;}
}

#endif
