export type CompanySettings={display_name:string;phone:string|null;address:string|null;pix_key?:string|null;revision:number;updated_at:string};
export type AppointmentDraft={id:string;customer_id:string|null;vehicle_id:string|null;starts_at:string|null;ends_at:string|null;notes:string|null;created_at:string};
export type InspectionDraft={id:string;order_id:string;phase:'entry'|'exit';content:Record<string,unknown>;created_at:string};
export type PhotoRef={id:string;order_id:string;inspection_id:string|null;object_path:string;mime_type:'image/jpeg'|'image/png'|'image/webp';size_bytes:number;created_at:string};
export const PHOTO_BUCKET='aroeira-order-photos'; // Reserved only; uploading is intentionally unavailable.
