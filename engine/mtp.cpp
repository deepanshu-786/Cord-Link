// Original adapter to libmtp's documented public API. Link against a separately
// installed libmtp (LGPL); no third-party source code is embedded here.
#define CORD_ENGINE_LIBRARY
#include "main.cpp"
#include <libmtp.h>
#include <memory>
using Dev=std::unique_ptr<LIBMTP_mtpdevice_t,decltype(&LIBMTP_Release_Device)>;
using File=std::unique_ptr<LIBMTP_file_t,decltype(&LIBMTP_destroy_file_t)>;
std::string str(const char*s){return s?s:"";}
std::string identity(const LIBMTP_raw_device_t&d){return std::to_string(d.bus_location)+":"+std::to_string(d.devnum)+":"+std::to_string(d.device_entry.vendor_id)+":"+std::to_string(d.device_entry.product_id);}
struct Raw {LIBMTP_raw_device_t *d=nullptr;int n=0;Raw(){auto r=LIBMTP_Detect_Raw_Devices(&d,&n);if(r==LIBMTP_ERROR_NO_DEVICE_ATTACHED)n=0;else check(r==LIBMTP_ERROR_NONE,"MTP detection failed");}~Raw(){free(d);}};
Dev open_dev(const std::string&serial){Raw r;for(int i=0;i<r.n;i++)if(identity(r.d[i])==serial){
 Dev d(LIBMTP_Open_Raw_Device_Uncached(&r.d[i]),LIBMTP_Release_Device);check(bool(d),"Cannot open MTP. Unlock phone, choose File Transfer, close other MTP apps.");return d;}
 throw std::runtime_error("MTP device disconnected. Refresh devices.");}
void mtp_devices(){Raw r;std::string a="[";for(int i=0;i<r.n;i++){auto &d=r.d[i];if(i)a+=",";a+="{\"serial\":"+j(identity(d))+",\"name\":"+j(str(d.device_entry.vendor)+" "+str(d.device_entry.product))+",\"status\":\"device\",\"transport\":\"MTP\"}";}line("{\"event\":\"result\",\"devices\":"+a+"]}");}
uint32_t u32(const std::string&s){auto n=number(s);check(n>=0&&n<=UINT32_MAX,"Invalid MTP identifier");return (uint32_t)n;}
std::pair<uint32_t,uint32_t> ids(const std::string&p){auto i=p.find('/');check(i!=std::string::npos&&p.find('/',i+1)==std::string::npos,"Invalid MTP object reference");return {u32(p.substr(0,i)),u32(p.substr(i+1))};}
std::string ref(uint32_t s,uint32_t i){return std::to_string(s)+"/"+std::to_string(i);}
std::vector<std::string> children(LIBMTP_mtpdevice_t*d,uint32_t storage,uint32_t parent,bool returnNames=false){
 std::vector<std::string>v;LIBMTP_Clear_Errorstack(d);auto *f=LIBMTP_Get_Files_And_Folders(d,storage,parent);if(!f&&LIBMTP_Get_Errorstack(d))throw std::runtime_error("MTP directory enumeration failed");
 while(f){auto *next=f->next;f->next=nullptr;File itemPtr(f,LIBMTP_destroy_file_t);if(f->filename){v.push_back(returnNames?f->filename:item(f->filename,ref(storage,f->item_id),f->filetype==LIBMTP_FILETYPE_FOLDER,f->filesize));}f=next;}return v;
}
void mtp_list(const std::string&s,const std::string&p){
 auto d=open_dev(s);std::vector<std::string>v;
 if(p=="/"){check(LIBMTP_Get_Storage(d.get(),LIBMTP_STORAGE_SORTBY_NOTSORTED)==0,"Cannot read MTP storage");for(auto*x=d->storage;x;x=x->next){auto name=str(x->StorageDescription);if(name.empty())name="Android storage";v.push_back(item(name,ref(x->id,LIBMTP_FILES_AND_FOLDERS_ROOT),true,0));}}
 else {auto [store,parent]=ids(p);v=children(d.get(),store,parent);}
 std::string a="[";for(auto&x:v){if(a.size()>1)a+=",";a+=x;}line("{\"event\":\"result\",\"items\":"+a+"]}");
}
struct Tick{steady_clock::time_point last=steady_clock::now();};
int cb(uint64_t sent,uint64_t total,void const *data){auto*t=const_cast<Tick*>(static_cast<Tick const*>(data));if(steady_clock::now()-t->last>=milliseconds(200)||sent==total){progress(sent,total);t->last=steady_clock::now();}return cancelled?1:0;}
void mtp_pull(const std::string&s,const std::string&src,const fs::path&dest){
 auto d=open_dev(s);auto[store,id]=ids(src);File f(LIBMTP_Get_Filemetadata(d.get(),id),LIBMTP_destroy_file_t);check(bool(f)&&f->storage_id==store&&f->filetype!=LIBMTP_FILETYPE_FOLDER,"MTP file no longer available");
 check(!fs::exists(dest),"Destination exists");auto tmp=temp_for(dest);Cleanup c{tmp};int fd=open(tmp.c_str(),O_WRONLY|O_TRUNC);check(fd>=0,"Cannot open staging file");
 Tick t;auto start=steady_clock::now();int ok=LIBMTP_Get_File_To_File_Descriptor(d.get(),id,fd,cb,&t);int fr=fsync(fd);close(fd);
 checkcancel();check(ok==0&&fr==0&&bytes(tmp)==(long long)f->filesize,"Incomplete MTP download; no final file written");commit_temp(tmp,dest);finish(f->filesize,start);
}
void mtp_push(const std::string&s,const fs::path&src,const std::string&parentref,const std::string&name){
 check(!name.empty()&&name!="."&&name!=".."&&name.find('/')==std::string::npos,"Invalid destination name");check(fs::is_regular_file(src)&&!fs::is_symlink(src),"Only regular files can be uploaded");
 auto d=open_dev(s);auto parsedParent=ids(parentref);auto store=parsedParent.first;auto parent=parsedParent.second;auto list=children(d.get(),store,parent,true);check(std::find(list.begin(),list.end(),name)==list.end(),"Destination exists");
 auto total=bytes(src);check(total>=0,"Cannot read source size");
 auto tmpname=".cord-link-"+std::to_string(getpid())+"-"+std::to_string(steady_clock::now().time_since_epoch().count())+".partial";
 check(std::find(list.begin(),list.end(),tmpname)==list.end(),"Temporary name collision");
 // Upload to a unique new object; rename only after verified size and fresh conflict check.
 File f(LIBMTP_new_file_t(),LIBMTP_destroy_file_t);check(bool(f),"Cannot allocate MTP descriptor");
 f->filename=strdup(tmpname.c_str());f->storage_id=store;f->parent_id=(parent==LIBMTP_FILES_AND_FOLDERS_ROOT?0:parent);f->filesize=total;f->filetype=LIBMTP_FILETYPE_UNKNOWN;f->modificationdate=time(nullptr);
 int fd=open(src.c_str(),O_RDONLY|O_NOFOLLOW);check(fd>=0,"Cannot open source file");Tick t;auto start=steady_clock::now();
 int ret=LIBMTP_Send_File_From_File_Descriptor(d.get(),fd,f.get(),cb,&t);close(fd);
 // Only remove an object verified to be the exact temporary object created by this transfer.
 auto cleanup=[&]{if(f->item_id){File m(LIBMTP_Get_Filemetadata(d.get(),f->item_id),LIBMTP_destroy_file_t);if(m&&m->storage_id==store&&str(m->filename)==tmpname)LIBMTP_Delete_Object(d.get(),f->item_id);}};
 try{checkcancel();check(ret==0&&f->item_id,"MTP upload failed or cancelled");File m(LIBMTP_Get_Filemetadata(d.get(),f->item_id),LIBMTP_destroy_file_t);check(m&&m->storage_id==store&&str(m->filename)==tmpname&&m->filesize==(uint64_t)total,"MTP uploaded size/name mismatch");
 auto after=children(d.get(),store,parent,true);check(std::find(after.begin(),after.end(),name)==after.end(),"Destination appeared during transfer");
 std::vector<char>nm(name.begin(),name.end());nm.push_back(0);
 check(LIBMTP_Set_Object_Filename(d.get(),f->item_id,nm.data())==0,"Device refused safe final rename");
 File final(LIBMTP_Get_Filemetadata(d.get(),f->item_id),LIBMTP_destroy_file_t);
 check(final&&str(final->filename)==name&&final->filesize==(uint64_t)total,"MTP final name/size unverified");finish(total,start);
 }catch(...){cleanup();throw;}
}
void mtp_mkdir(const std::string&s,const std::string&p,const std::string&name){
 check(!name.empty()&&name!="."&&name!=".."&&name.find('/')==std::string::npos,"Invalid folder name");
 auto d=open_dev(s);auto[store,parent]=ids(p);
 auto names=children(d.get(),store,parent,true);check(std::find(names.begin(),names.end(),name)==names.end(),"Destination exists");
 std::vector<char>n(name.begin(),name.end());n.push_back(0);
 auto i=LIBMTP_Create_Folder(d.get(),n.data(),parent==LIBMTP_FILES_AND_FOLDERS_ROOT?0:parent,store);
 check(i!=0,"Device refused folder creation");line("{\"event\":\"result\",\"path\":"+j(ref(store,i))+"}");
}
void mtp_rename(const std::string&s,const std::string&p,const std::string&name){
 check(!name.empty()&&name!="."&&name!=".."&&name.find('/')==std::string::npos,"Invalid destination name");
 auto d=open_dev(s);auto[store,id]=ids(p);check(id!=LIBMTP_FILES_AND_FOLDERS_ROOT,"Cannot rename a storage root");
 File f(LIBMTP_Get_Filemetadata(d.get(),id),LIBMTP_destroy_file_t);check(bool(f)&&f->storage_id==store,"MTP item no longer available");
 auto parent=f->parent_id==0?LIBMTP_FILES_AND_FOLDERS_ROOT:f->parent_id;
 auto names=children(d.get(),store,parent,true);check(std::find(names.begin(),names.end(),name)==names.end(),"Destination exists");
 std::vector<char>n(name.begin(),name.end());n.push_back(0);
 check(LIBMTP_Set_Object_Filename(d.get(),id,n.data())==0,"Device refused rename");line("{\"event\":\"result\"}");
}
void mtp_storage(const std::string&s,const std::string&p){
 auto d=open_dev(s);check(LIBMTP_Get_Storage(d.get(),LIBMTP_STORAGE_SORTBY_NOTSORTED)==0,"Storage unavailable");
 uint64_t cap=0,avail=0;bool found=false;uint32_t store=p=="/"?0:ids(p).first;
 for(auto*x=d->storage;x;x=x->next){if(p=="/"||x->id==store){found=true;check(x->MaxCapacity<=uint64_t(LLONG_MAX)-cap&&x->FreeSpaceInBytes<=uint64_t(LLONG_MAX)-avail,"Storage size overflow");cap+=x->MaxCapacity;avail+=x->FreeSpaceInBytes;}}
 check(found,"Storage disconnected");line("{\"event\":\"result\",\"capacity\":"+std::to_string(cap)+",\"available\":"+std::to_string(avail)+"}");
}
void mtp_remove_empty(const std::string&s,const std::string&p,bool dir){
 auto d=open_dev(s);auto[store,id]=ids(p);check(id!=LIBMTP_FILES_AND_FOLDERS_ROOT,"Cannot remove storage root");
 File f(LIBMTP_Get_Filemetadata(d.get(),id),LIBMTP_destroy_file_t);
 check(f&&f->storage_id==store&&(f->filetype==LIBMTP_FILETYPE_FOLDER)==dir,"Item changed");
 if(dir)check(children(d.get(),store,id).empty(),"Folder is not empty; recursive deletion is disabled");
 check(LIBMTP_Delete_Object(d.get(),id)==0,"Device refused delete");
 line("{\"event\":\"result\"}");
}
int main(int argc,char**argv){signal(SIGTERM,stop);signal(SIGINT,stop);try{
 LIBMTP_Init();check(argc>=2,"Usage: cord-mtp devices | list SERIAL PATH | pull SERIAL OBJECT TARGET | push SERIAL SOURCE DIRECTORY NAME");
 std::string c=argv[1];if(c=="devices"&&argc==2)mtp_devices();else if(c=="list"&&argc==4)mtp_list(argv[2],argv[3]);else if(c=="pull"&&argc==5)mtp_pull(argv[2],argv[3],argv[4]);else if(c=="push"&&argc==6)mtp_push(argv[2],argv[3],argv[4],argv[5]);else if(c=="mkdir"&&argc==5)mtp_mkdir(argv[2],argv[3],argv[4]);else if(c=="rename"&&argc==5)mtp_rename(argv[2],argv[3],argv[4]);else if(c=="storage"&&argc==4)mtp_storage(argv[2],argv[3]);else if(c=="remove"&&argc==5)mtp_remove_empty(argv[2],argv[3],std::string(argv[4])=="folder");else throw std::runtime_error("Wrong arguments");return 0;
 }catch(const std::exception&e){line("{\"event\":\"error\",\"message\":"+j(e.what())+"}");return cancelled?130:1;}}
