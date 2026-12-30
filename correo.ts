// =====================================================================
// Edge Function «correo» · Correos de la app Arco Ríos (Gmail o Resend)
// Supabase → Edge Functions → Deploy a new function → nombre: correo
// Pegar este archivo completo. En Settings de la función, apagar
// «Verify JWT with legacy secret» (la función revisa los permisos sola).
//
// Secrets (Edge Functions → Secrets). Se envía con Gmail si están:
//   GMAIL_USER         = tu correo de Gmail (ej. joel@gmail.com)
//   GMAIL_APP_PASSWORD = contraseña de aplicación de Google (16 letras)
//   CORREO_NOMBRE      = (opcional) nombre del remitente, ej. «Joel Guido · Arco Ríos»
// Si no, con Resend: RESEND_API_KEY y CORREO_DE (dominio verificado en Resend).
//
// Acciones (POST con JSON):
//   { accion: "diario" }                  → cron de cada día 8:00 (con x-cron-secreto):
//                                           recordatorios del día y, los miércoles, el brief del Consejo
//   { accion: "prueba" }                  → correo de prueba a quien lo pide
//   { accion: "brief_vista", fecha }      → arma el brief de esa reunión sin enviarlo
//   { accion: "brief_enviar", fecha }     → envía ya el brief a los invitados
//   { accion: "acta_vista", fecha }       → arma el acta de esa reunión
//   { accion: "acta_enviar", fecha }      → marca la reunión terminada y envía el resumen a todo el Consejo
//                                           (fecha, asistencia, alertas de IGHO si están encendidas, informe financiero con su archivo,
//                                           decisiones, tareas y temas con hora; opcional: informe de 3 meses)
//   { accion: "enviar_recordatorio", id } → envía ya un recordatorio
// =====================================================================
import { createClient } from "npm:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@6.9.16";

const URL_APP = "https://joelguido-beep.github.io/Arco-app/";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secreto",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const resp = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

// ---------- Fechas (hora de Ecuador, UTC-5) ----------
const hoyEc = () => new Date(Date.now() - 5 * 3600 * 1000).toISOString().slice(0, 10);
const dt = (f: string) => new Date(f + "T12:00:00Z");
const ymd = (d: Date) => d.toISOString().slice(0, 10);
const sumar = (f: string, n: number) => { const d = dt(f); d.setUTCDate(d.getUTCDate() + n); return ymd(d); };
const dow = (f: string) => dt(f).getUTCDay();
const fmtLargo = (f: string) => { const s = new Intl.DateTimeFormat("es-EC", { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" }).format(dt(f)); return s[0].toUpperCase() + s.slice(1); };
const fmtCorto = (f: string) => new Intl.DateTimeFormat("es-EC", { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" }).format(dt(f));
const hhmm = (h?: string | null) => (h ? h.slice(0, 5) : "");
// Los dos domingos antes del evento (para anunciarlo)
const domingosAntes = (f: string) => { let d = sumar(f, -1); while (dow(d) !== 0) d = sumar(d, -1); return [sumar(d, -7), d]; };

const esc = (s: unknown) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]!));
const TIPO_EV: Record<string, string> = { evento: "Evento", actividad: "Actividad", predica: "Prédica", reunion: "Reunión", otro: "Otro" };
// Las prédicas no son eventos: nunca se anuncian
const seAnuncia = (e: any) => e?.tipo !== "predica";

// ---------- Plantilla ----------
const plantilla = (titulo: string, cuerpo: string) => `<!doctype html><html><body style="margin:0;background:#F4F1EC;font-family:Arial,Helvetica,sans-serif;color:#111144">
<div style="max-width:600px;margin:0 auto;padding:24px 16px">
  <div style="background:#223382;color:#F4F1EC;padding:20px 22px"><div style="font-size:12px;letter-spacing:2px;opacity:.8">ARCO RÍOS</div>
    <div style="font-size:22px;font-weight:bold;margin-top:6px">${esc(titulo)}</div></div>
  <div style="background:#fff;border:1px solid #DAD1C8;border-top:0;padding:20px 22px;font-size:15px;line-height:1.5">${cuerpo}
    <p style="margin:24px 0 0"><a href="${URL_APP}" style="background:#223382;color:#F4F1EC;padding:10px 16px;text-decoration:none;border-radius:4px;display:inline-block">Abrir la app</a></p></div>
  <div style="font-size:12px;color:#6b6f8f;padding:12px 4px">Enviado por la app de Arco Ríos.</div>
</div></body></html>`;
const h3 = (t: string) => `<h3 style="font-size:15px;margin:22px 0 8px;padding-bottom:4px;border-bottom:2px solid #F98513">${t}</h3>`;
const ul = (xs: string[]) => `<ul style="margin:0;padding-left:20px">${xs.map((x) => `<li style="margin:4px 0">${x}</li>`).join("")}</ul>`;

// ---------- Envío: Gmail (si hay GMAIL_USER) o Resend ----------
type Dest = { nombre: string; email: string };
const b64 = (u: Uint8Array) => { let s = ""; for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000)); return btoa(s); };
let smtp: ReturnType<typeof nodemailer.createTransport> | null = null;
type Adjunto = { filename: string; content: Uint8Array; contentType?: string };
async function enviar(dest: Dest[], asunto: string, html: string, adjuntos: Adjunto[] = []) {
  const gu = Deno.env.get("GMAIL_USER"), gp = Deno.env.get("GMAIL_APP_PASSWORD");
  if (gu && gp) {
    smtp ||= nodemailer.createTransport({ host: "smtp.gmail.com", port: 465, secure: true, auth: { user: gu, pass: gp.replace(/\s+/g, "") } });
    const from = { name: Deno.env.get("CORREO_NOMBRE") || "Arco Ríos", address: gu };
    let ok = 0;
    for (const d of dest) { await smtp.sendMail({ from, to: d.nombre ? { name: d.nombre, address: d.email } : d.email, subject: asunto, html, attachments: adjuntos.map((a) => ({ filename: a.filename, content: a.content, contentType: a.contentType })) }); ok++; }
    return ok;
  }
  const key = Deno.env.get("RESEND_API_KEY"), de = Deno.env.get("CORREO_DE");
  if (!key || !de) throw new Error("Falta configurar el correo: GMAIL_USER y GMAIL_APP_PASSWORD en los secrets de la función «correo»");
  let ok = 0;
  if (adjuntos.length) {   // el envío por lotes de Resend no lleva adjuntos: uno por uno
    const att = adjuntos.map((a) => ({ filename: a.filename, content: b64(a.content) }));
    for (const d of dest) {
      const r = await fetch("https://api.resend.com/emails", { method: "POST", headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({ from: de, to: [d.email], subject: asunto, html, attachments: att }) });
      if (!r.ok) throw new Error(`Resend ${r.status}: ${await r.text()}`);
      ok++;
    }
    return ok;
  }
  for (let i = 0; i < dest.length; i += 100) {
    const lote = dest.slice(i, i + 100).map((d) => ({ from: de, to: [d.email], subject: asunto, html }));
    const r = await fetch("https://api.resend.com/emails/batch", {
      method: "POST", headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" }, body: JSON.stringify(lote),
    });
    if (!r.ok) throw new Error(`Resend ${r.status}: ${await r.text()}`);
    ok += lote.length;
  }
  return ok;
}
async function destinatarios(destinos: string[], personas: string[]): Promise<Dest[]> {
  const { data, error } = await admin.rpc("correo_destinatarios", { p_destinos: destinos || [], p_personas: personas || [] });
  if (error) throw error;
  return (data || []) as Dest[];
}
const registrar = (tipo: string, asunto: string, personas: number, detalle?: string) =>
  admin.from("correos_enviados").insert({ tipo, asunto, personas, detalle: detalle || null });

// ---------- Recordatorio de un evento ----------
async function enviarRecordatorio(id: number) {
  const { data: r } = await admin.from("cal_recordatorios").select("*, cal_eventos(*)").eq("id", id).maybeSingle();
  if (!r || !r.cal_eventos) throw new Error("Recordatorio no encontrado");
  const e = r.cal_eventos;
  // Una prédica no se anuncia: su recordatorio es un aviso de quién predica (para que el Consejo lo tenga presente)
  const pred = !seAnuncia(e) && r.clase !== "planificar";
  const clase = pred ? "predica" : r.clase;
  const etiqueta = pred ? "Quién predica" : clase === "anunciar" ? "Para anunciar" : clase === "planificar" ? "Para planificar" : "Recordatorio";
  const asunto = pred ? `Quién predica el ${fmtCorto(e.fecha)}: ${e.responsable || e.titulo}` : `${etiqueta}: ${e.titulo} · ${fmtCorto(e.fecha)}`;
  const [d1, d2] = domingosAntes(e.fecha);
  const cuerpo = `
    ${r.mensaje ? `<p style="margin:0 0 14px;padding:12px 14px;background:#FFF4EA;border-left:4px solid #F98513">${esc(r.mensaje).replace(/\n/g, "<br>")}</p>` : ""}
    <table style="border-collapse:collapse;width:100%;font-size:15px">
      <tr><td style="padding:4px 12px 4px 0;color:#6b6f8f">Qué</td><td><b>${esc(e.titulo)}</b> · ${TIPO_EV[e.tipo] || ""}</td></tr>
      <tr><td style="padding:4px 12px 4px 0;color:#6b6f8f">Cuándo</td><td>${fmtLargo(e.fecha)}${e.hora ? ", " + hhmm(e.hora) : ""}${e.fecha_fin && e.fecha_fin !== e.fecha ? " al " + fmtLargo(e.fecha_fin) : ""}</td></tr>
      ${e.lugar ? `<tr><td style="padding:4px 12px 4px 0;color:#6b6f8f">Dónde</td><td>${esc(e.lugar)}</td></tr>` : ""}
      ${e.responsable ? `<tr><td style="padding:4px 12px 4px 0;color:#6b6f8f">${e.tipo === "predica" ? "Predica" : "Responsable"}</td><td>${esc(e.responsable)}</td></tr>` : ""}
    </table>
    ${e.descripcion ? `<p style="margin:14px 0 0">${esc(e.descripcion).replace(/\n/g, "<br>")}</p>` : ""}
    ${pred ? `<p style="margin:14px 0 0">Para tu información: le toca predicar${e.responsable ? " a <b>" + esc(e.responsable) + "</b>" : ""} el ${fmtLargo(e.fecha).toLowerCase()}. No es un anuncio.</p>` : ""}
    ${clase === "anunciar" ? `<p style="margin:14px 0 0">Se anuncia los domingos <b>${fmtLargo(d1)}</b> y <b>${fmtLargo(d2)}</b>.</p>` : ""}
    ${clase === "planificar" ? `<p style="margin:14px 0 0">Faltan ${Math.round((dt(e.fecha).getTime() - dt(hoyEc()).getTime()) / 86400000 / 7)} semanas. Es buen momento para planificarlo.</p>` : ""}`;
  const dest = await destinatarios(r.destinos, r.personas);
  if (!dest.length) {
    await admin.from("cal_recordatorios").update({ enviado_en: new Date().toISOString(), enviados: 0, error: "Nadie de la lista tiene correo" }).eq("id", id);
    return 0;
  }
  const n = await enviar(dest, asunto, plantilla(asunto, cuerpo));
  await admin.from("cal_recordatorios").update({ enviado_en: new Date().toISOString(), enviados: n, error: null }).eq("id", id);
  await registrar("recordatorio", asunto, n);
  return n;
}

// ---------- Reunión de la semana ----------
// La reunión cuyo brief sale el miércoles «hoy» (o la próxima desde «hoy»): la agendada entre hoy y hoy+6,
// o la del horario habitual.
async function reunionDesde(hoy: string) {
  const { data: cfg } = await admin.from("consejo_config").select("*").eq("id", 1).maybeSingle();
  const { data: rs } = await admin.from("consejo_reuniones").select("*").gte("fecha", hoy).lte("fecha", sumar(hoy, 6)).order("fecha").limit(1);
  if (rs?.[0]) return { reu: rs[0], cfg };
  if (cfg?.dia_semana != null) {
    let f = hoy; while (dow(f) !== cfg.dia_semana) f = sumar(f, 1);
    return { reu: { fecha: f, tipo: cfg.tipo || "Consejo", hora: cfg.hora, lugar: cfg.lugar, notas: null, invitados: null, mensaje: null, resumen_enviado_en: null, _nueva: true }, cfg };
  }
  return { reu: null, cfg };
}
async function reunionDe(fecha: string) {
  const { data: cfg } = await admin.from("consejo_config").select("*").eq("id", 1).maybeSingle();
  const { data: r } = await admin.from("consejo_reuniones").select("*").eq("fecha", fecha).maybeSingle();
  return r || { fecha, tipo: cfg?.tipo || "Consejo", hora: cfg?.hora, lugar: cfg?.lugar, notas: null, invitados: null, mensaje: null, resumen_enviado_en: null, _nueva: true };
}
// El miércoles de la semana de la reunión (el mismo día o antes)
const miercolesDe = (f: string) => sumar(f, -((dow(f) - 3 + 7) % 7));
const nombreDe = async (ids: string[]) => {
  if (!ids?.length) return new Map<string, string>();
  const { data } = await admin.from("personas").select("id, nombres, apellidos").in("id", ids);
  return new Map((data || []).map((p) => [p.id, `${p.nombres} ${p.apellidos || ""}`.trim()]));
};
const PASTORAL: Record<string, [string, string]> = { fallecimiento: ["🕊️", "Fallecimiento"], hospitalizacion: ["🏥", "Hospitalización"], celebracion: ["🎉", "Celebración"], otro: ["🙏", "Cuidado pastoral"] };
const CAT: Record<string, string> = { tema: "Tema", tarea: "Tarea", decision: "Decisión", reporte: "Reporte", nota: "Nota" };
// Invitados por defecto (si la reunión no los tiene guardados): el Consejo semanal; el tercer miércoles o el Consejo ampliado, también el ampliado
const tercerMiercoles = (f: string) => { const d = dt(f); return d.getUTCDay() === 3 && d.getUTCDate() >= 15 && d.getUTCDate() <= 21; };
async function invitadosDe(reu: any): Promise<string[] | null> {
  if (reu.invitados?.length) return reu.invitados;
  const { data: cfg } = await admin.from("consejo_config").select("semanales, mensuales").eq("id", 1).maybeSingle();
  const sem = cfg?.semanales || [], men = cfg?.mensuales || [];
  if (!sem.length) return null;
  return reu.tipo === "Consejo ampliado" || tercerMiercoles(reu.fecha) ? [...new Set([...sem, ...men])] : sem;
}
const fila = (k: string, v: string) => `<tr><td style="padding:4px 12px 4px 0;color:#6b6f8f;width:90px;vertical-align:top">${k}</td><td>${v}</td></tr>`;
const parrafos = (t: string) => esc(t).replace(/\n{2,}/g, "</p><p style=\"margin:10px 0 0\">").replace(/\n/g, "<br>");
const vacio = '<p style="margin:0;color:#6b6f8f">Nada por ahora.</p>';

// ---------- Brief del miércoles ----------
async function armarBrief(reu: any) {
  const f = reu.fecha, w = miercolesDe(f);
  const dom1 = sumar(w, 4), dom2 = sumar(w, 11);   // los dos domingos para anunciar
  const [ag, pa, ta, ev] = await Promise.all([
    admin.from("consejo_agenda").select("*").eq("estado", "pendiente").order("creado_en"),
    admin.from("consejo_pastoral").select("*").eq("reunion_fecha", f).order("creado_en"),
    admin.from("consejo_tareas").select("descripcion, responsables, fecha, vence").eq("completado", false).is("descartada_en", null),
    admin.from("cal_eventos").select("*").gte("fecha", w).lte("fecha", sumar(w, 49)).order("fecha"),
  ]);
  const temas = (ag.data || []).filter((a) => !a.reunion_fecha || a.reunion_fecha <= f);
  const invIds = await invitadosDe(reu);
  const inv = invIds ? await nombreDe(invIds) : null;
  const invitados = inv ? [...inv.values()].sort() : null;
  const eventos = ev.data || [];
  const anunciar = eventos.filter((e) => seAnuncia(e) && domingosAntes(e.fecha)[0] === dom1);
  const predican = eventos.filter((e) => !seAnuncia(e) && (e.fecha === dom1 || e.fecha === dom2));   // aviso, no anuncio
  const proximos = eventos.filter((e) => e.fecha <= sumar(w, 42));
  const tareas = (ta.data || []).sort((a, b) => (a.vence || "9999") < (b.vence || "9999") ? -1 : (a.vence || "9999") > (b.vence || "9999") ? 1 : (a.fecha < b.fecha ? 1 : -1));
  const tipo = reu.tipo || "Consejo";
  const asunto = `${tipo === "Consejo ampliado" ? "Consejo ampliado" : "Consejo"} · ${fmtCorto(f)}${reu.hora ? " " + hhmm(reu.hora) : ""}`;
  const cuerpo = `
    <table style="border-collapse:collapse;width:100%;font-size:15px;margin-bottom:6px">
      ${fila("Reunión", `<b>${esc(tipo)}</b>`)}
      ${fila("Cuándo", `${fmtLargo(f)}${reu.hora ? ", " + hhmm(reu.hora) : ""}`)}
      ${fila("Dónde", reu.lugar ? esc(reu.lugar) : "Por confirmar")}
      ${fila("Invitados", invitados ? esc(invitados.join(", ")) : "El Consejo")}
    </table>
    ${reu.notas ? `<p style="margin:8px 0 0">${parrafos(reu.notas)}</p>` : ""}
    ${reu.reflexion ? `${h3(esc(reu.reflexion_titulo || "Para esta semana"))}<p style="margin:0">${parrafos(reu.reflexion)}</p>` : ""}
    ${reu.mensaje ? `${h3("Palabra para el Consejo")}<div style="padding:12px 16px;background:#F4F1EC;border-left:4px solid #223382"><p style="margin:0">${parrafos(reu.mensaje)}</p></div>` : ""}
    ${h3(`Temas para conversar (${temas.length})`)}${temas.length ? ul(temas.map((a) => `<b>${esc(a.titulo)}</b>${a.categoria && a.categoria !== "tema" ? ` <span style="color:#6b6f8f">· ${CAT[a.categoria]}</span>` : ""}${a.quien ? ` <span style="color:#6b6f8f">(${esc(a.quien)})</span>` : ""}${a.detalle ? `<br><span style="color:#3B3F6B">${esc(a.detalle)}</span>` : ""}`)) : vacio}
    ${h3("Cuidado pastoral")}${(pa.data || []).length ? ul((pa.data || []).map((x) => `${PASTORAL[x.tipo]?.[0] || ""} <b>${PASTORAL[x.tipo]?.[1] || ""}:</b> ${esc(x.texto)}`)) : vacio}
    ${h3("Quién predica")}${predican.length ? ul(predican.map((e) => `${fmtLargo(e.fecha)}: <b>${esc(e.responsable || "Por confirmar")}</b> <span style="color:#6b6f8f">· ${esc(e.titulo)}</span>`)) : vacio}
    ${h3(`Para anunciar los domingos ${fmtCorto(dom1)} y ${fmtCorto(dom2)}`)}${anunciar.length ? ul(anunciar.map((e) => `<b>${esc(e.titulo)}</b> · ${fmtLargo(e.fecha)}${e.hora ? ", " + hhmm(e.hora) : ""}${e.lugar ? " · " + esc(e.lugar) : ""}${e.responsable ? ` <span style="color:#6b6f8f">(${esc(e.responsable)})</span>` : ""}`)) : vacio}
    ${proximos.length ? h3("Próximas 6 semanas") + ul(proximos.map((e) => `${fmtCorto(e.fecha)}${e.hora ? " " + hhmm(e.hora) : ""} · <b>${esc(e.titulo)}</b> <span style="color:#6b6f8f">${TIPO_EV[e.tipo] || ""}${e.responsable ? " · " + esc(e.responsable) : ""}</span>`)) : ""}
    ${h3(`Pendientes (${tareas.length})`)}${tareas.length ? ul(tareas.map((t) => `${esc(t.descripcion)}${t.responsables ? ` <span style="color:#6b6f8f">— ${esc(t.responsables)}</span>` : ""}${t.vence ? ` · <span style="color:${t.vence < hoyEc() ? "#C0392B" : "#F98513"}">${t.vence < hoyEc() ? "venció" : "vence"} ${fmtCorto(t.vence)}</span>` : ""}`)) : vacio}`;
  return { asunto, html: plantilla(asunto, cuerpo), para: invitados };
}
async function enviarBrief(reu: any, forzar: boolean) {
  if (!reu) return { enviados: 0, nota: "No hay reunión agendada ni horario habitual" };
  if (reu.tipo === "No hay reunión") return { enviados: 0, nota: "Esta semana no hay reunión" };
  if (!forzar && reu.resumen_enviado_en) return { enviados: 0, nota: "Ya se envió" };
  const b = await armarBrief(reu);
  const invIds = await invitadosDe(reu);
  const dest = invIds ? await destinatarios([], invIds) : await destinatarios(["consejo"], []);
  const n = dest.length ? await enviar(dest, b.asunto, b.html) : 0;
  const { _nueva, ...row } = reu;
  await admin.from("consejo_reuniones").upsert({ ...row, resumen_enviado_en: new Date().toISOString() }, { onConflict: "fecha" });
  await registrar("brief", b.asunto, n);
  return { enviados: n, a: dest.map((d) => d.nombre) };
}

// ---------- Acta: al terminar la reunión, a todo el Consejo ----------
// Hora 12 h: 19:15 → 7:15 pm
const h12 = (h?: string | null) => { if (!h) return ""; const [H, M] = h.split(":").map(Number); return `${((H + 11) % 12) + 1}:${String(M).padStart(2, "0")} ${H < 12 ? "am" : "pm"}`; };
const BIT: Record<string, string> = { inicio: "Inicio", tema: "Se habló de", nota: "Nota", decision: "Decisión", pendiente_nuevo: "Nuevo pendiente", pendiente_hecho: "Pendiente completado", fin: "Fin" };
// Resumen de la reunión (colores de la app): fecha y asistencia, alertas de IGHO, informe financiero,
// decisiones, tareas y temas conversados con la hora; si se pidió, el informe de 3 meses
const barra = (t: string, color = "#223382") => `<div style="background:${color};color:#F4F1EC;padding:9px 14px;font-size:13px;font-weight:bold;letter-spacing:1px;margin:26px 0 0">${t}</div>`;
const tabla = (cab: string[], filas: string[][], anchos: string[] = []) => `<table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:14px">
  <tr>${cab.map((c, i) => `<td style="background:#EBE6DF;color:#5A5F86;font-size:11px;font-weight:bold;letter-spacing:.5px;text-transform:uppercase;padding:7px 10px;${anchos[i] ? "width:" + anchos[i] + ";" : ""}">${c}</td>`).join("")}</tr>
  ${filas.map((f) => `<tr>${f.map((c, i) => `<td style="padding:9px 10px;border-bottom:1px solid #EBE6DF;vertical-align:top;${i === 0 ? "color:#223382;font-weight:bold;white-space:nowrap;" : ""}">${c}</td>`).join("")}</tr>`).join("")}</table>`;
const nada = (t = "Nada en esta reunión.") => `<p style="margin:10px 0 0;color:#6b6f8f">${t}</p>`;
const horaEc = (iso?: string | null) => (iso ? new Date(Date.parse(iso) - 5 * 3600 * 1000).toISOString().slice(11, 16) : "");
const plata = (n: number) => "$ " + Number(n).toLocaleString("es-EC", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const gris = (t: string) => `<span style="color:#6b6f8f">${t}</span>`;
const pct = (n: number, d: number) => (d ? Math.round((n / d) * 1000) / 10 : 0);
// Los últimos 3 meses completos antes de la reunión
const rango3 = (f: string) => { const d = dt(f); const fin = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 0)), ini = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() - 3, 1)); return [ymd(ini), ymd(fin)]; };

async function armarActa(reu: any) {
  const f = reu.fecha;
  const [de, tn, tc, no, as, cf] = await Promise.all([
    admin.from("consejo_decisiones").select("*").eq("fecha", f).order("id"),
    admin.from("consejo_tareas").select("*").eq("fecha", f).order("id"),
    admin.from("consejo_tareas").select("*").eq("completado_en", f).order("id"),
    admin.from("consejo_notas").select("*, consejo_tareas(descripcion)").eq("fecha", f).order("creado_en"),
    admin.from("consejo_asistencia").select("nombre, persona_id, creado_en").eq("reunion_fecha", f).order("nombre"),
    admin.from("consejo_config").select("alertas_igho_en_acta").eq("id", 1).maybeSingle(),
  ]);
  // Alertas de IGHO e interesados: solo si están encendidas (consejo_config.alertas_igho_en_acta; apagadas mientras los IGHO no usan la app)
  const conAlertas = !!(cf.data as any)?.alertas_igho_en_acta;
  const al = conAlertas ? await admin.rpc("consejo_alertas_igho") : null;
  const { data: bit } = await admin.from("consejo_bitacora").select("*").eq("reunion_fecha", f).order("hora").order("creado_en");
  const log = bit || [];
  // La hora de cada cosa: su línea en la bitácora; si no tiene, cuándo se creó
  const horaDe = (tipo: string, id: number, creado?: string) => { const b = log.find((x) => x.tipo === tipo && x.ref_id === id); return hhmm(b?.hora) || horaEc(creado); };
  const ordenar = (xs: { h: string; c: string[] }[]) => xs.sort((a, b) => (a.h || "99") < (b.h || "99") ? -1 : 1).map((x) => x.c);
  const tipo = reu.tipo || "Consejo";
  const asunto = `Resumen · ${tipo} ${fmtCorto(f)}`;
  const presentes = (as.data || []).filter((x) => x.nombre);
  const invIds = await invitadosDe(reu);
  const invNombres = invIds ? await nombreDe(invIds) : new Map<string, string>();
  const vinieron = new Set(presentes.map((x) => x.persona_id));
  const faltaron = [...invNombres.entries()].filter(([id]) => !vinieron.has(id)).map(([, n]) => n).sort();
  const ini = log.find((b) => b.tipo === "inicio"), fin = log.find((b) => b.tipo === "fin");
  const horario = ini ? `${h12(ini.hora)}${fin ? " – " + h12(fin.hora) : ""}` : reu.hora ? h12(reu.hora) : "";

  // Alertas de IGHO
  const A = !al || al.error ? null : al.data as any;
  const sinAs = A?.sin_asistencia || [], inter = A?.interesados || [];
  const alertas = !conAlertas ? "" : !A ? nada("No se pudieron revisar las alertas.")
    : !sinAs.length && !inter.length ? `<p style="margin:10px 0 0;color:#1E7B4F">✓ Todos los IGHO registraron asistencia y no hay interesados sin seguimiento.</p>`
    : (sinAs.length ? `<p style="margin:12px 0 6px;font-weight:bold">IGHO sin asistencia registrada (${sinAs.length})</p>` + tabla(["IGHO", "Líder", "Alerta", "Cobertura"],
        sinAs.map((x: any) => [esc(x.igho), esc(x.lider || "—"), `<span style="color:#B42318;font-weight:bold">${x.semanas == null ? "Nunca ha registrado asistencia" : x.semanas >= 2 ? `Sin registrar hace ${x.semanas} semanas` : "No registró la semana pasada"}</span>`, esc(x.cobertura || "—")])) : "")
      + (inter.length ? `<p style="margin:16px 0 6px;font-weight:bold">Interesados que no han ido ni fueron agregados (${inter.length})</p>` + tabla(["IGHO", "Persona", "Alerta", "Cobertura"],
        inter.map((x: any) => [esc(x.igho), esc(x.persona || "—"), `<span style="color:#A85400;font-weight:bold">Interesado hace ${x.dias} días${x.contactado ? " · ya contactado" : " · sin contactar"}</span>`, esc(x.cobertura || "—")])) : "");

  // Informe financiero
  const hayFz = reu.finanzas_archivo || reu.finanzas_ingresos != null || reu.finanzas_egresos != null || reu.finanzas_nota;
  const ing = reu.finanzas_ingresos != null ? Number(reu.finanzas_ingresos) : null, egr = reu.finanzas_egresos != null ? Number(reu.finanzas_egresos) : null;
  const cifra = (t: string, v: string, fondo = "#F4F1EC") => `<td style="padding:4px"><div style="background:${fondo};padding:12px 14px"><div style="font-size:11px;letter-spacing:.5px;text-transform:uppercase;color:#5A5F86">${t}</div><div style="font-size:22px;font-weight:bold;margin-top:2px">${v}</div></div></td>`;
  const finanzas = !hayFz ? nada("Todavía no se subió el informe del tesorero.")
    : `${reu.finanzas_mes ? `<p style="margin:12px 0 4px;font-weight:bold">${esc(reu.finanzas_mes)}</p>` : ""}
      ${ing != null || egr != null ? `<table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;margin:6px -4px 0"><tr>
        ${ing != null ? cifra("Ingresos", plata(ing)) : ""}${egr != null ? cifra("Egresos", plata(egr)) : ""}${ing != null && egr != null ? cifra("Saldo del mes", plata(ing - egr), ing - egr >= 0 ? "#E8F1EA" : "#FBEAE8") : ""}</tr></table>` : ""}
      ${reu.finanzas_nota ? `<p style="margin:10px 0 0">${parrafos(reu.finanzas_nota)}</p>` : ""}
      ${reu.finanzas_archivo ? `<p style="margin:10px 0 0">📎 Adjunto: <b>${esc(reu.finanzas_nombre || "Informe financiero")}</b></p>` : ""}`;

  // Decisiones, tareas, temas
  const decisiones = ordenar((de.data || []).map((d) => ({ h: horaDe("decision", d.id, d.creado_en), c: [h12(horaDe("decision", d.id, d.creado_en)), `${d.tema ? `<b>${esc(d.tema)}:</b> ` : ""}${parrafos(d.texto)}`] })));
  const tareas = ordenar((tn.data || []).map((t) => ({ h: horaDe("pendiente_nuevo", t.id, t.creado_en), c: [h12(horaDe("pendiente_nuevo", t.id, t.creado_en)), `${esc(t.descripcion)}${t.responsables ? `<br>${gris(esc(t.responsables))}` : ""}`, t.vence ? fmtCorto(t.vence) : "—"] })));
  const generales = (no.data || []).filter((n) => !n.tarea_id), deTareas = (no.data || []).filter((n) => n.tarea_id);
  const temas = ordenar([
    ...generales.map((n) => ({ h: horaDe("nota", n.id, n.creado_en), c: [h12(horaDe("nota", n.id, n.creado_en)), `${n.tema ? `<b>${esc(n.tema)}:</b> ` : ""}${parrafos(n.texto)}`] })),
    ...log.filter((b) => b.tipo === "tema").map((b) => ({ h: hhmm(b.hora), c: [h12(b.hora), parrafos(b.texto || "")] })),
    ...deTareas.map((n: any) => ({ h: horaEc(n.creado_en), c: [h12(horaEc(n.creado_en)), `${esc(n.texto)} ${gris(`(avance en: ${esc(n.consejo_tareas?.descripcion || "")})`)}`] })),
  ]);
  const hechos = ordenar((tc.data || []).map((t) => ({ h: horaDe("pendiente_hecho", t.id), c: [h12(horaDe("pendiente_hecho", t.id)) || "—", `✓ ${esc(t.descripcion)}${t.responsables ? " " + gris("— " + esc(t.responsables)) : ""}`] })));

  // Informe de 3 meses (corto)
  let informe = "";
  if (reu.informe_en_correo) {
    const [d1, d2] = rango3(f);
    const { data: I, error } = await admin.rpc("consejo_informe", { p_desde: d1, p_hasta: d2 });
    if (!error && I) {
      const S = I.servicio, B = I.bautizos, G = I.igho, base = S.base || 1;
      informe = barra(`INFORME DE 3 MESES · ${fmtCorto(d1).toUpperCase()} – ${fmtCorto(d2).toUpperCase()}`) + tabla(["Indicador", "Dato"], [
        ["Domingos", `Promedio <b>${I.promedio_domingo}</b> en ${I.domingos.length} domingos`],
        ["IGHO", `<b>${G.miembros_inicio} → ${G.miembros}</b> miembros · ${G.activos} IGHO${G.nuevos ? ` (${G.nuevos} nuevos)` : ""} · entraron ${G.entraron}, salieron ${G.salieron}`],
        ["Asistencia IGHO", (I.igho_meses || []).map((m: any) => `${m.mes.slice(5)}/${m.mes.slice(0, 4)}: ${m.reuniones} reuniones, ${m.reuniones ? Math.round(m.asistentes / m.reuniones) : 0} por reunión`).join("<br>") || "Sin reuniones registradas"],
        ["Clases nuevas", (I.clases || []).map((c: any) => `${esc(c.nombre)}: ${c.inscritos} inscritos, ${c.terminaron} terminaron`).join("<br>") || "Ninguna"],
        ["Bautizos", `<b>${B.periodo}</b> en el periodo · ${pct(B.igho_bautizados, B.igho_miembros)}% de los miembros de IGHO bautizados · ${pct(B.nuevos_bautizados, B.nuevos)}% de los ${B.nuevos} nuevos`],
        ["Sirven", `<b>${pct(S.total, base)}%</b> (${S.total} de ${S.base}) · Kidz ${pct(S.kidz, base)}% · Anfitriones ${pct(S.anfitriones, base)}% · Arco Worship ${pct(S.worship, base)}% · Bienvenida ${pct(S.bienvenida, base)}% · Líderes IGHO ${pct(S.lideres_igho, base)}% · Apoyos ${pct(S.apoyos_igho, base)}%`],
      ], ["130px"]);
    }
  }

  const cuerpo = `
    <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:15px">
      ${fila("Fecha", `<b>${fmtLargo(f)}</b>${horario ? " · " + horario : ""}`)}
      ${fila("Reunión", esc(tipo) + (reu.lugar ? " · " + esc(reu.lugar) : ""))}
      ${fila("Asistieron", presentes.length ? `<b>${presentes.length}</b>: ${esc(presentes.map((x) => x.nombre).join(", "))}` : "No se tomó asistencia")}
      ${faltaron.length ? fila("No vinieron", esc(faltaron.join(", "))) : ""}
    </table>
    ${conAlertas ? barra("⚠ ALERTAS DE IGHO", "#B42318") + alertas : ""}
    ${barra("INFORME FINANCIERO")}${finanzas}
    ${barra(`DECISIONES (${decisiones.length})`)}${decisiones.length ? tabla(["Hora", "Decisión"], decisiones, ["70px"]) : nada()}
    ${barra(`TAREAS (${tareas.length})`)}${tareas.length ? tabla(["Hora", "Tarea · responsable", "Vence"], tareas, ["70px", "", "80px"]) : nada()}
    ${barra(`TEMAS CONVERSADOS (${temas.length})`)}${temas.length ? tabla(["Hora", "Nota"], temas, ["70px"]) : nada()}
    ${hechos.length ? barra(`PENDIENTES COMPLETADOS (${hechos.length})`) + tabla(["Hora", "Pendiente"], hechos, ["70px"]) : ""}
    ${informe}`;
  return { asunto, html: plantilla(asunto, cuerpo), asistieron: presentes.map((x) => x.nombre) };
}
async function enviarActa(fecha: string) {
  const reu = await reunionDe(fecha);
  const a = await armarActa(reu);
  const adjuntos: Adjunto[] = [];
  if ((reu as any).finanzas_archivo) {
    const { data: blob, error } = await admin.storage.from("consejo").download((reu as any).finanzas_archivo);
    if (error) throw new Error("No se pudo adjuntar el informe financiero: " + error.message);
    adjuntos.push({ filename: (reu as any).finanzas_nombre || "Informe financiero", content: new Uint8Array(await blob.arrayBuffer()), contentType: blob.type || undefined });
  }
  const dest = await destinatarios(["consejo"], []);
  const n = dest.length ? await enviar(dest, a.asunto, a.html, adjuntos) : 0;
  const { _nueva, ...row } = reu as any;
  await admin.from("consejo_reuniones").upsert({ ...row, terminada_en: row.terminada_en || new Date().toISOString(), acta_enviada_en: new Date().toISOString() }, { onConflict: "fecha" });
  await registrar("acta", a.asunto, n);
  return { enviados: n, a: dest.map((d) => d.nombre) };
}

// ---------- ¿Quién llama? ----------
async function usuario(req: Request) {
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) return null;
  const { data } = await admin.auth.getUser(token);
  return data.user || null;
}
async function esConsejo(uid: string) {
  const { data } = await admin.from("usuarios_roles").select("rol").eq("user_id", uid).in("rol", ["admin", "anciano"]);
  return !!data?.length;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));
    const hoy = hoyEc();

    if (body.accion === "diario") {
      const { data: s } = await admin.from("ajustes_privados").select("valor").eq("clave", "cron_secreto").single();
      if (!s?.valor || req.headers.get("x-cron-secreto") !== s.valor) return resp({ error: "Sin permiso" }, 401);
      const out: Record<string, unknown> = { fecha: hoy, recordatorios: 0 };
      const { data: due } = await admin.from("cal_recordatorios").select("id, cal_eventos(fecha)").is("enviado_en", null).lte("envio", hoy);
      for (const r of due || []) {
        if ((r as any).cal_eventos?.fecha < hoy) {
          await admin.from("cal_recordatorios").update({ enviado_en: new Date().toISOString(), enviados: 0, error: "El evento ya pasó" }).eq("id", r.id);
          continue;
        }
        try { await enviarRecordatorio(r.id); out.recordatorios = (out.recordatorios as number) + 1; }
        catch (e) { console.error(e); await admin.from("cal_recordatorios").update({ error: String((e as Error).message || e) }).eq("id", r.id); }
      }
      if (dow(hoy) === 3) {
        const { reu, cfg } = await reunionDesde(hoy);
        if (cfg?.brief_miercoles !== false) {
          try { out.brief = await enviarBrief(reu, false); } catch (e) { console.error(e); out.brief = { error: String((e as Error).message || e) }; }
        }
      }
      return resp(out);
    }

    const u = await usuario(req);
    if (!u) return resp({ error: "Inicia sesión" }, 401);
    if (!(await esConsejo(u.id))) return resp({ error: "Solo el Consejo y el administrador" }, 403);

    if (body.accion === "prueba") {
      const { data: pf } = await admin.from("perfiles").select("persona_id").eq("user_id", u.id).maybeSingle();
      const dest = await destinatarios([], pf?.persona_id ? [pf.persona_id] : []);
      if (!dest.length && u.email && !u.email.endsWith("@arcorios.app")) dest.push({ nombre: "", email: u.email });
      if (!dest.length) return resp({ error: "No tienes correo guardado. Agrégalo en Mi perfil." }, 400);
      const n = await enviar(dest, "Correos de Arco Ríos ✓", plantilla("Correos activados ✓", "<p style=\"margin:0\">Así te llegarán los recordatorios, el brief del miércoles y el acta del Consejo.</p>"));
      await registrar("prueba", "Prueba", n, dest[0].email);
      return resp({ enviados: n, a: dest[0].email });
    }
    const fechaOk = (f: unknown) => typeof f === "string" && /^\d{4}-\d{2}-\d{2}$/.test(f);
    if (body.accion === "brief_vista" || body.accion === "brief_enviar") {
      const reu = fechaOk(body.fecha) ? await reunionDe(body.fecha) : (await reunionDesde(hoy)).reu;
      if (!reu) return resp({ error: "No hay reunión agendada ni horario habitual" }, 400);
      if (body.accion === "brief_enviar") return resp(await enviarBrief(reu, true));
      const b = await armarBrief(reu);
      const invIds = await invitadosDe(reu);
      const dest = invIds ? await destinatarios([], invIds) : await destinatarios(["consejo"], []);
      return resp({ ...b, para: dest.map((d) => d.nombre), fecha: reu.fecha });
    }
    if (body.accion === "acta_vista" || body.accion === "acta_enviar") {
      if (!fechaOk(body.fecha)) return resp({ error: "Falta la fecha de la reunión" }, 400);
      if (body.accion === "acta_enviar") return resp(await enviarActa(body.fecha));
      const a = await armarActa(await reunionDe(body.fecha));
      const dest = await destinatarios(["consejo"], []);
      return resp({ ...a, para: dest.map((d) => d.nombre) });
    }
    if (body.accion === "enviar_recordatorio") return resp({ enviados: await enviarRecordatorio(Number(body.id)) });

    return resp({ error: "Acción desconocida" }, 400);
  } catch (e) {
    console.error(e);
    return resp({ error: (e as Error).message || String(e) }, 500);
  }
});
