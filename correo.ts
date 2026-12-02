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
//   { accion: "acta_enviar", fecha }      → marca la reunión terminada y envía el acta a todo el Consejo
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
let smtp: ReturnType<typeof nodemailer.createTransport> | null = null;
async function enviar(dest: Dest[], asunto: string, html: string) {
  const gu = Deno.env.get("GMAIL_USER"), gp = Deno.env.get("GMAIL_APP_PASSWORD");
  if (gu && gp) {
    smtp ||= nodemailer.createTransport({ host: "smtp.gmail.com", port: 465, secure: true, auth: { user: gu, pass: gp.replace(/\s+/g, "") } });
    const from = { name: Deno.env.get("CORREO_NOMBRE") || "Arco Ríos", address: gu };
    let ok = 0;
    for (const d of dest) { await smtp.sendMail({ from, to: d.nombre ? { name: d.nombre, address: d.email } : d.email, subject: asunto, html }); ok++; }
    return ok;
  }
  const key = Deno.env.get("RESEND_API_KEY"), de = Deno.env.get("CORREO_DE");
  if (!key || !de) throw new Error("Falta configurar el correo: GMAIL_USER y GMAIL_APP_PASSWORD en los secrets de la función «correo»");
  let ok = 0;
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
  const etiqueta = r.clase === "anunciar" ? "Para anunciar" : r.clase === "planificar" ? "Para planificar" : "Recordatorio";
  const asunto = `${etiqueta}: ${e.titulo} · ${fmtCorto(e.fecha)}`;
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
    ${r.clase === "anunciar" ? `<p style="margin:14px 0 0">Se anuncia los domingos <b>${fmtLargo(d1)}</b> y <b>${fmtLargo(d2)}</b>.</p>` : ""}
    ${r.clase === "planificar" ? `<p style="margin:14px 0 0">Faltan ${Math.round((dt(e.fecha).getTime() - dt(hoyEc()).getTime()) / 86400000 / 7)} semanas. Es buen momento para planificarlo.</p>` : ""}`;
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
const CAT: Record<string, string> = { tema: "Tema", tarea: "Tarea", decision: "Decisión", reporte: "Reporte" };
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
  const inv = reu.invitados?.length ? await nombreDe(reu.invitados) : null;
  const invitados = inv ? [...inv.values()].sort() : null;
  const eventos = ev.data || [];
  const anunciar = eventos.filter((e) => domingosAntes(e.fecha)[0] === dom1);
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
  const dest = reu.invitados?.length ? await destinatarios([], reu.invitados) : await destinatarios(["consejo"], []);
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
async function armarActa(reu: any) {
  const f = reu.fecha;
  const [de, tn, tc, no, at, as] = await Promise.all([
    admin.from("consejo_decisiones").select("*").eq("fecha", f).order("id"),
    admin.from("consejo_tareas").select("*").eq("fecha", f).order("id"),
    admin.from("consejo_tareas").select("*").eq("completado_en", f).order("id"),
    admin.from("consejo_notas").select("*, consejo_tareas(descripcion)").eq("fecha", f).order("creado_en"),
    admin.from("consejo_agenda").select("*").eq("tratado_en", f).order("creado_en"),
    admin.from("consejo_asistencia").select("nombre, persona_id").eq("reunion_fecha", f).order("nombre"),
  ]);
  const { data: bit } = await admin.from("consejo_bitacora").select("*").eq("reunion_fecha", f).order("hora").order("creado_en");
  const tipo = reu.tipo || "Consejo";
  const asunto = `Acta · ${tipo} ${fmtCorto(f)}`;
  const asistieron = (as.data || []).map((x) => x.nombre).filter(Boolean);
  const generales = (no.data || []).filter((n) => !n.tarea_id), deTareas = (no.data || []).filter((n) => n.tarea_id);
  const cuerpo = `
    <table style="border-collapse:collapse;width:100%;font-size:15px;margin-bottom:6px">
      ${fila("Reunión", `<b>${esc(tipo)}</b> · ${fmtLargo(f)}${reu.hora ? ", " + hhmm(reu.hora) : ""}`)}
      ${reu.lugar ? fila("Dónde", esc(reu.lugar)) : ""}
      ${fila("Asistieron", asistieron.length ? `${asistieron.length}: ${esc(asistieron.join(", "))}` : "No se tomó asistencia")}
    </table>
    ${(bit || []).length ? h3("Cómo fue la reunión") + `<table style="border-collapse:collapse;width:100%;font-size:15px">${(bit || []).map((b) => `<tr>
      <td style="padding:6px 12px 6px 0;color:#223382;font-weight:bold;white-space:nowrap;vertical-align:top">${h12(b.hora)}${b.hora_fin ? "–" + h12(b.hora_fin) : ""}</td>
      <td style="padding:6px 0;vertical-align:top;border-bottom:1px solid #F4F1EC"><span style="color:#6b6f8f">${BIT[b.tipo] || ""}${b.tipo === "inicio" || b.tipo === "fin" ? "" : ":"}</span>
        ${b.tipo === "decision" ? `<b>${parrafos(b.texto || "")}</b>` : b.tipo === "pendiente_hecho" ? `✓ ${esc(b.texto || "")}` : parrafos(b.texto || "")}</td></tr>`).join("")}</table>` : ""}
    ${h3(`Decisiones (${(de.data || []).length})`)}${(de.data || []).length ? ul((de.data || []).map((d) => `${d.tema ? `<b>${esc(d.tema)}:</b> ` : ""}${parrafos(d.texto)}`)) : vacio}
    ${h3(`Notas (${generales.length})`)}${generales.length ? ul(generales.map((n) => `${n.tema ? `<b>${esc(n.tema)}:</b> ` : ""}${parrafos(n.texto)}`)) : vacio}
    ${h3(`Pendientes completados (${(tc.data || []).length})`)}${(tc.data || []).length ? ul((tc.data || []).map((t) => `✓ ${esc(t.descripcion)}${t.responsables ? ` <span style="color:#6b6f8f">— ${esc(t.responsables)}</span>` : ""}`)) : vacio}
    ${h3(`Pendientes nuevos (${(tn.data || []).length})`)}${(tn.data || []).length ? ul((tn.data || []).map((t) => `${esc(t.descripcion)}${t.responsables ? ` <span style="color:#6b6f8f">— ${esc(t.responsables)}</span>` : ""}${t.vence ? ` · vence ${fmtCorto(t.vence)}` : ""}`)) : vacio}
    ${deTareas.length ? h3("Avances en pendientes") + ul(deTareas.map((n: any) => `${esc(n.texto)} <span style="color:#6b6f8f">(sobre: ${esc(n.consejo_tareas?.descripcion || "")})</span>`)) : ""}
    ${(at.data || []).length ? h3("Temas tratados") + ul((at.data || []).map((a) => `${esc(a.titulo)}${a.categoria && a.categoria !== "tema" ? ` <span style="color:#6b6f8f">· ${CAT[a.categoria]}</span>` : ""}`)) : ""}`;
  return { asunto, html: plantilla(asunto, cuerpo), asistieron };
}
async function enviarActa(fecha: string) {
  const reu = await reunionDe(fecha);
  const a = await armarActa(reu);
  const dest = await destinatarios(["consejo"], []);
  const n = dest.length ? await enviar(dest, a.asunto, a.html) : 0;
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
      const dest = reu.invitados?.length ? await destinatarios([], reu.invitados) : await destinatarios(["consejo"], []);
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
