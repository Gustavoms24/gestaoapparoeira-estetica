import{validGrant,type AdminGrant}from'./admin-model';
// Capability lives only in process memory; never persist in Web Storage or URL.
let grant:AdminGrant|null=null;
export function setAdminGrant(value:AdminGrant|null){grant=value}
export function getAdminGrant(){return validGrant(grant)?grant:null}
