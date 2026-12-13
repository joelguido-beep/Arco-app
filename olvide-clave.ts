// =====================================================================
// Edge Function «olvide-clave» · «¿Olvidaste tu contraseña?» (app Arco Ríos)
// Pública (Verify JWT apagado): la usa la pantalla de ingreso sin sesión.
// Recibe { telefono, fecha } (fecha de nacimiento AAAA-MM-DD).
// Si coinciden con una cuenta que tiene correo, crea una contraseña temporal y
// la envía SOLO al correo de esa cuenta (nunca se muestra en pantalla).
// La respuesta es siempre la misma, coincida o no (no revela si la cuenta existe).
// Límites: 3 pedidos por celular por hora (6 por día), 10 por conexión por hora,
// 60 en total por hora. Todo queda en clave_olvidada_intentos (39_perfil_completo_clave.sql).
// Envía con los mismos secrets que «correo»: GMAIL_USER, GMAIL_APP_PASSWORD,
// CORREO_NOMBRE (opcional).
// =====================================================================
import { createClient } from "npm:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@6.9.16";

const URL_APP = "https://joelguido-beep.github.io/Arco-app/";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const RESPUESTA = {
  ok: true,
  mensaje: "Si el celular y la fecha coinciden con una cuenta que tiene correo, te enviamos una contraseña temporal. Revisa tu correo (también en Spam o Promociones).",
};

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

const normalizarTelefono = (t: string) => {
  let d = String(t || "").replace(/\D/g, "");
  if (d.startsWith("593")) d = "0" + d.slice(3);
  if (d.length === 9 && d.startsWith("9")) d = "0" + d;
  return d;
};

// Contraseña temporal: ARCO- + 8 caracteres sin letras que se confunden (0/O, 1/I/L)
const claveTemporal = () => {
  const abc = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
  const r = crypto.getRandomValues(new Uint32Array(8));
  let s = ""; for (const n of r) s += abc[n % abc.length];
  return `ARCO-${s.slice(0, 4)}-${s.slice(4)}`;
};

const esc = (s: unknown) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]!));

let smtp: ReturnType<typeof nodemailer.createTransport> | null = null;
async function enviarCorreo(para: string, asunto: string, html: string) {
  const gu = Deno.env.get("GMAIL_USER"), gp = Deno.env.get("GMAIL_APP_PASSWORD");
  if (!gu || !gp) throw new Error("Faltan GMAIL_USER y GMAIL_APP_PASSWORD en los secrets de Edge Functions");
  smtp ||= nodemailer.createTransport({ host: "smtp.gmail.com", port: 465, secure: true, auth: { user: gu, pass: gp.replace(/\s+/g, "") } });
  const nombre = Deno.env.get("CORREO_NOMBRE") || "Arco Ríos";
  await smtp.sendMail({ from: { name: nombre, address: gu }, to: para, subject: asunto, html });
}

const correoHtml = (nombre: string, clave: string, usuario: string) => `<!doctype html><html><body style="margin:0;background:#F4F1EC;font-family:Arial,Helvetica,sans-serif;color:#111144">
<div style="max-width:600px;margin:0 auto;padding:24px 16px">
  <div style="background:#223382;color:#F4F1EC;padding:20px 22px"><div style="font-size:12px;letter-spacing:2px;opacity:.8">ARCO RÍOS</div>
    <div style="font-size:22px;font-weight:bold;margin-top:6px">Tu contraseña temporal</div></div>
  <div style="background:#fff;border:1px solid #DAD1C8;border-top:0;padding:20px 22px;font-size:15px;line-height:1.5">
    <p>Hola ${esc(nombre)},</p>
    <p>Pediste una contraseña nueva para la app de Arco Ríos. Ingresa con:</p>
    <p style="margin:0">Usuario: <b>${esc(usuario)}</b></p>
    <p style="margin:4px 0 0">Contraseña temporal: <b style="font-size:20px;letter-spacing:1px;font-family:monospace">${esc(clave)}</b></p>
    <p>Al entrar, la app te pedirá crear tu propia contraseña.</p>
    <p style="color:#555;font-size:13px">Si tú no pediste esto, avisa a tu líder o al administrador de la app.</p>
    <p style="margin:24px 0 0"><a href="${URL_APP}" style="background:#223382;color:#F4F1EC;padding:10px 16px;text-decoration:none;border-radius:4px;display:inline-block">Abrir la app</a></p></div>
</div></body></html>`;

async function contar(col: "telefono" | "ip" | null, valor: string | null, desdeMs: number) {
  let q = admin.from("clave_olvidada_intentos").select("id", { count: "exact", head: true })
    .gte("creado_en", new Date(Date.now() - desdeMs).toISOString());
  if (col) q = q.eq(col, valor);
  const { count } = await q;
  return count || 0;
}
const registrar = (telefono: string, ip: string, resultado: string) =>
  admin.from("clave_olvidada_intentos").insert({ telefono, ip, resultado });

async function procesar(tel: string, fecha: string, ip: string) {
  try {
    const { data: cuentas, error } = await admin.rpc("clave_olvidada_buscar", { p_tel: tel, p_fecha: fecha });
    if (error) throw error;
    if (!cuentas?.length) return void (await registrar(tel, ip, "no_coincide"));
    let enviados = 0;
    for (const c of cuentas) {
      if (!c.email_destino) continue;
      const { data: u } = await admin.auth.admin.getUserById(c.user_id);
      const login = u?.user?.email || "";
      const usuario = login.endsWith("@arcorios.app") ? login.split("@")[0] : login;
      const clave = claveTemporal();
      // Primero el correo: si no sale, la contraseña de antes sigue sirviendo
      await enviarCorreo(c.email_destino, "Tu contraseña temporal · Arco Ríos", correoHtml(c.nombre || "", clave, usuario));
      const r = await admin.auth.admin.updateUserById(c.user_id, { password: clave, user_metadata: { cambiar_clave: true } });
      if (r.error) throw r.error;
      enviados++;
    }
    await registrar(tel, ip, enviados ? "enviado" : "sin_correo");
  } catch (e) {
    console.error("olvide-clave:", e);
    await registrar(tel, ip, "error");
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Método no permitido" }, 405);
  try {
    const body = await req.json().catch(() => ({}));
    const tel = normalizarTelefono(body.telefono);
    const fecha = String(body.fecha || "");
    if (!/^09\d{8}$/.test(tel)) return json({ error: "Escribe tu celular de 10 dígitos (09…)" }, 400);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(fecha) || isNaN(Date.parse(fecha + "T12:00:00Z"))) return json({ error: "Elige tu fecha de nacimiento" }, 400);
    const ip = (req.headers.get("x-forwarded-for") || "").split(",")[0].trim() || "?";

    const HORA = 3600 * 1000;
    const [porTel, porTelDia, porIp, total] = await Promise.all([
      contar("telefono", tel, HORA), contar("telefono", tel, 24 * HORA), contar("ip", ip, HORA), contar(null, null, HORA),
    ]);
    if (porTel >= 3 || porTelDia >= 6 || porIp >= 10 || total >= 60) {
      await registrar(tel, ip, "limite");
      return json({ error: "Ya se hicieron varios pedidos. Espera una hora e inténtalo otra vez, o pide ayuda a tu líder." }, 429);
    }

    // Se responde de inmediato y el envío sigue en segundo plano,
    // así la respuesta no revela si la cuenta existe.
    const tarea = procesar(tel, fecha, ip);
    // @ts-ignore EdgeRuntime existe en Supabase
    if (typeof EdgeRuntime !== "undefined") EdgeRuntime.waitUntil(tarea); else await tarea;
    return json(RESPUESTA);
  } catch (e) {
    console.error(e);
    return json({ error: "No se pudo procesar el pedido. Inténtalo más tarde." }, 500);
  }
});
