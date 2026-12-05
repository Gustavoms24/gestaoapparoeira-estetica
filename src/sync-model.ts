export type SyncDomain='orders'|'registry'|'catalog'|'company'|'products';
export async function readVersioned<T>(previous:{version:string;data:T}|null,readVersion:()=>Promise<string>,load:()=>Promise<T>,force=false){
 const version=await readVersion();
 if(!force&&previous&&previous.version===version)return previous;
 // Capture the token BEFORE loading. Any intervening mutation is picked up by the next poll.
 return {version,data:await load()};
}
