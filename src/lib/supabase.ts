import { createClient } from '@supabase/supabase-js';
const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const key = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;
export const isConfigured = Boolean(url && key && !url.includes('YOUR_PROJECT'));
export const supabase = createClient(url || 'https://placeholder.supabase.co', key || 'placeholder-anon-key');
export type Profile = { id:string; full_name:string; role:'master_admin'|'volunteer'; active:boolean };
export type Household = { id:string; household_code:string; head_name:string; phone:string|null; address:string; booth_id:string; status:'pending'|'completed'|'flagged'; last_visit_at:string|null; booth?:{name:string;booth_number:number} };
