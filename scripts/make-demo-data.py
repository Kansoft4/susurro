#!/usr/bin/env python3
"""Crea datos de ejemplo (inventados) para capturas y videos sin mostrar tus dictados reales.

Uso:
  python3 scripts/make-demo-data.py /tmp/susurro-demo
  SUSURRO_DATA_DIR=/tmp/susurro-demo SUSURRO_DEMO=1 SUSURRO_APPEARANCE=light \
      build/Susurro.app/Contents/MacOS/Susurro
"""
import datetime as dt, json, os, sys, uuid

out = sys.argv[1] if len(sys.argv) > 1 else "/tmp/susurro-demo"
os.makedirs(os.path.join(out, "Reuniones"), exist_ok=True)
now = dt.datetime.now().astimezone().replace(second=0, microsecond=0)
REF = dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)

dictations = [
    (0, 12, "Perfecto, nos vemos el jueves a las diez en la oficina. Llevo el borrador de la propuesta.", 6.1),
    (0, 47, "Hola Camila, ¿me confirmas si ya quedó lista la factura de noviembre? La necesito para cerrar el mes.", 7.4),
    (0, 95, "Agregar al README una sección de preguntas frecuentes y un GIF de cómo funciona la tecla fn.", 6.8),
    (0, 160, "Gracias por la reunión de hoy. Te comparto el resumen y las tareas que quedaron pendientes.", 6.2),
    (1, 30, "El deploy quedó listo en producción. Si ven algún error en el checkout, me avisan por aquí.", 7.0),
    (1, 80, "Recordarme comprar café, pan y fruta antes de las siete.", 3.9),
    (1, 140, "La idea es que la landing cargue en menos de un segundo y que el botón principal se vea sin hacer scroll.", 8.3),
]
history = []
for days, minutes, text, secs in dictations:
    date = now - dt.timedelta(days=days, minutes=minutes)
    history.append({"id": str(uuid.uuid4()).upper(), "date": (date - REF).total_seconds(), "raw": text,
                    "text": text, "usedAI": True, "seconds": 0.9, "audioSeconds": secs})
json.dump(history, open(os.path.join(out, "historial.json"), "w"), ensure_ascii=False)

# Estadísticas de ejemplo: 45 días de dictados inventados (sin texto), para la pantalla Estadísticas.
import random
random.seed(7)
apps = [("Slack", 34), ("Mail", 22), ("Notion", 16), ("Claude", 14), ("WhatsApp", 9), ("Cursor", 5)]
fillers = ["eh", "mmm", "este", "em"]
with open(os.path.join(out, "estadisticas.jsonl"), "w") as f:
    for day in range(44, -1, -1):
        if random.random() < 0.12 and day > 6:
            continue                       # algunos días sin dictar
        base = now - dt.timedelta(days=day)
        for _ in range(random.randint(6, 22) if base.weekday() < 5 else random.randint(0, 6)):
            hour = random.choices(range(24), weights=[0,0,0,0,0,0,1,2,5,8,9,7,4,5,7,8,7,5,3,2,2,1,1,0])[0]
            when = base.replace(hour=hour, minute=random.randint(0, 59))
            words = max(3, int(random.gauss(26, 14)))
            used = random.random() < 0.58
            stat = {"date": when.timestamp(), "words": words, "audio": words / random.uniform(2.3, 2.9),
                    "usedAI": used, "app": random.choices([a for a, _ in apps], weights=[w for _, w in apps])[0],
                    "latency": random.uniform(0.45, 0.95) if used else random.uniform(0.12, 0.24),
                    "selfCorrections": 1 if used and random.random() < 0.2 else 0}
            if used and random.random() < 0.7:
                stat["fillers"] = {random.choices(fillers, weights=[6, 3, 2, 1])[0]: random.randint(1, 3)}
            f.write(json.dumps(stat) + "\n")

meetings = [
    (0, "10.30", "Lanzamiento del menú de temporada", 34, """### En pocas palabras
El equipo cerró el precio del nuevo aperitivo y el plan de lanzamiento: fotos el jueves, página el martes 15 y anuncios en Instagram durante dos semanas.

### Puntos clave
- El aperitivo cuesta 18.000 por persona y se venderá en 45.000.
- Laura hace la sesión de fotos el jueves; las fotos editadas llegan el lunes.
- Presupuesto de anuncios: 800.000 para las primeras dos semanas.

### Decisiones
- Precio final de 45.000 por persona.
- Publicar la página el martes 15.

### Tareas y próximos pasos
- [ ] Escribir los textos de los anuncios — Yo, el viernes
- [ ] Armar las campañas en Instagram — Andrés
- [ ] Confirmar el precio con el proveedor de vinos — Andrés, mañana""",
     [("00:00:04", "Yo", "Bueno, arrancamos. La idea hoy es cerrar el lanzamiento del menú de temporada."),
      ("00:00:12", "Otros", "Traje los costos. El aperitivo nos sale en 18.000 por persona y lo pensábamos vender en 45.000."),
      ("00:01:03", "Yo", "Me parece bien el precio. ¿Cuándo tendríamos las fotos para la web?"),
      ("00:01:10", "Otros", "Laura puede hacer la sesión el jueves en la mañana y tendría las fotos editadas el lunes."),
      ("00:02:41", "Yo", "Hagamos anuncios con 800.000 para las primeras dos semanas. Yo escribo los textos y te los mando el viernes.")]),
    (1, "16.00", "Revisión semanal de diseño", 22, """### En pocas palabras
Se revisó el avance del rediseño de la app: el onboarding está listo y falta ajustar el modo oscuro antes de la entrega.

### Puntos clave
- El onboarding pasó las pruebas con cinco usuarios.
- El modo oscuro tiene problemas de contraste en los botones secundarios.

### Decisiones
- La entrega se mueve al miércoles para corregir el contraste.

### Tareas y próximos pasos
- [ ] Ajustar colores del modo oscuro — Valeria
- [ ] Preparar el video de la demo — Yo""",
     [("00:00:06", "Otros", "El onboarding ya quedó; lo probamos con cinco personas y nadie se perdió."),
      ("00:03:20", "Yo", "Genial. ¿Y el modo oscuro cómo va?"),
      ("00:03:28", "Otros", "Hay problemas de contraste en los botones secundarios, necesitamos dos días más.")]),
    (2, "09.15", "Llamada con el proveedor de café", 15, """### En pocas palabras
El proveedor mantiene el precio hasta marzo y puede entregar cada quince días.

### Puntos clave
- Precio congelado hasta marzo.
- Entregas quincenales a partir de enero.

### Decisiones
- Pasar a entregas quincenales.

### Tareas y próximos pasos
- [ ] Enviar la orden de compra de enero — Yo""",
     [("00:00:09", "Otros", "Les podemos mantener el precio hasta marzo sin problema."),
      ("00:00:21", "Yo", "Perfecto. ¿Podrían entregar cada quince días en lugar de cada semana?"),
      ("00:00:30", "Otros", "Sí, a partir de enero lo cuadramos así.")]),
]
for days, hm, title, minutes, summary, lines in meetings:
    day = (now - dt.timedelta(days=days)).strftime("%Y-%m-%d")
    meses = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]
    d = now - dt.timedelta(days=days)
    md = f"# {title}\n\nFecha: {d.day} de {meses[d.month-1]} de {d.year}, {hm.replace('.', ':')} · Duración: {minutes} min · Transcrito en tu Mac con Susurro\n\n"
    md += f"## Resumen\n\n{summary}\n\n## Transcripción\n\n"
    md += "".join(f"**[{t}] {who}:** {text}\n\n" for t, who, text in lines)
    open(os.path.join(out, "Reuniones", f"{day} {hm} Reunión.md"), "w").write(md)
print("Datos de ejemplo en", out)
