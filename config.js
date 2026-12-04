// Copie ce fichier en "config.js" (cp config.example.js config.js) puis remplace les deux valeurs.
// Tu les trouves dans Supabase > Project Settings > API.
//
// Ces deux valeurs sont PUBLIQUES par conception (la clé "anon" est faite pour être dans un
// navigateur) : la sécurité repose sur la RLS et les fonctions SQL, pas sur le secret de cette clé.
// NE METS JAMAIS ici la clé "service_role".

export const SUPABASE_URL = 'https://guoeawadhvimpnkqeutj.supabase.co';
export const SUPABASE_ANON_KEY = 'sb_publishable_bLtZrnGxnfU4zLbUKsi4Xw_2XFov5o3';

// Clé PUBLIQUE des notifications push (scripts/push-keys.ts). La clé privée, elle, reste
// uniquement dans les secrets Supabase. Vide = notifications désactivées.
export const VAPID_PUBLIC_KEY = 'BC9mRm4-8YctOzt_FSj3Qo42SZp1qgye7-XpaI7dXCpG7GUrLICLJhd4WWg0jZSdnXsy8MHCdFI-I3WLkEYhA3w';
