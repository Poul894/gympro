# GymPro

App para gimnasios: un mismo sistema para varios gimnasios clientes.

## Archivos
- `gympro-nueva.html` — versión actual de la app (single-file).
- `publicar/index.html` — build lista para publicar (copia de la versión actual).
- `index.html` — versión anterior.
- `gympro_nube.sql` — esquema de la base de datos en la nube (para una base nueva, ya incluye QR y Mercado Pago).
- `migraciones/` — cambios para una base que ya está andando. Se pegan en orden en Supabase > SQL Editor.
- `supabase/functions/` — funciones del servidor: cobrar con Mercado Pago (`mp-checkout` y `mp-webhook`) y subir videos de máquinas (`video-subir`).
- `prompts-videos.html` — prompts para videos de marketing.
- `imagenes/` — imágenes de referencia.

## Nube
La configuración de la nube (`NUBE.url` / `NUBE.clave`) va vacía en el repo. No subas claves acá.

## Botón Volver
Todas las pantallas que no son el inicio tienen un botón **Volver** arriba a la izquierda, y el botón atrás del celular hace lo mismo (cierra la ventana abierta, retrocede un paso del alta o vuelve a la pantalla anterior). Durante un entrenamiento, atrás pregunta antes de salir.

## Ingreso con QR
- El socio abre **Mi QR** en la app (botón en Hoy). El código cambia cada 30 segundos y está firmado con un secreto propio de cada socio, así que una captura de pantalla vieja no sirve.
- Recepción entra a **Ingreso QR** en el panel y lo lee con la cámara del celular o la compu, o con un lector USB (los lectores escriben el código y apretan Enter).
- Si la cuota está al día, registra el ingreso del día solo. Si está vencida, no tiene plan o está dado de baja, avisa y ofrece cobrar, dejar pasar igual o ver la ficha. También avisa si debe plata, si ya usó sus días de la semana o si la cuota vence pronto.
- La lectura de QR usa la cámara del navegador; en compus donde el navegador no la trae se usa la librería jsQR que va incluida en el archivo.

## Cobro con Mercado Pago
Cada gimnasio cobra en su propia cuenta de Mercado Pago (Checkout Pro). La plata va directo al gimnasio.
- **Socio:** si su cuota vence en 7 días o menos, o debe plata, ve el botón para pagar con Mercado Pago. Cuando Mercado Pago aprueba el pago, la cuota se extiende sola y el pago aparece en la caja como *Mercado Pago*.
- **Recepción:** al cobrar una cuota o un saldo puede generar un link (con QR) y mandarlo por WhatsApp.
- En modo prueba (sin nube) el pago se simula, para mostrar cómo funciona sin cobrar.

### Cómo activarlo (una sola vez)
1. **Base:** si la base ya existía, pegar `migraciones/2026-12-18_qr_y_mercadopago.sql` en Supabase > SQL Editor > Run. Se puede correr más de una vez y no borra datos.
2. **Funciones del servidor** (con la [CLI de Supabase](https://supabase.com/docs/guides/cli), desde esta carpeta):
   ```
   supabase login
   supabase link --project-ref TU-PROYECTO
   supabase functions deploy mp-checkout --no-verify-jwt
   supabase functions deploy mp-webhook --no-verify-jwt
   supabase functions deploy video-subir --no-verify-jwt
   ```
   `--no-verify-jwt` hace falta porque Mercado Pago llama al webhook sin sesión. Las dos funciones validan todo contra la base.
3. **Opcional:** `supabase secrets set APP_URL=https://dirección-de-la-app` si querés que después de pagar el socio vuelva siempre a esa dirección (si no, vuelve a la página desde donde pagó).
4. **Cada dueño de gimnasio** entra al panel > Configuración > Mercado Pago y pega el **Access Token de producción** de su cuenta: en mercadopago.com.ar/developers > Tus integraciones, crea una aplicación de Checkout Pro y copia el Access Token de producción (empieza con `APP_USR-`). La app le muestra estos mismos pasos. Para probar sin plata real se puede pegar uno de prueba (`TEST-`).

El token de cada gimnasio queda guardado en la base (tabla `gp_gym_secrets`), nunca vuelve a la app y solo lo leen las funciones del servidor. No hay ninguna clave de Mercado Pago en el repo.

### Cómo se protege
- El webhook no le cree al aviso: le vuelve a pedir el pago a Mercado Pago con el token del gimnasio y solo lo registra si está aprobado, en pesos, por el monto completo y es una orden de ese gimnasio. Si el aviso llega dos veces, la segunda no hace nada.
- Si el monto o la moneda no coinciden, la orden queda en estado `revisar` y no toca la cuota.
- Anular un movimiento de Mercado Pago en la caja no devuelve la plata: la devolución se hace desde Mercado Pago.

## Socios con DNI
- **Alta escaneando el DNI:** en Socios > **Escanear DNI**, recepción pasa el código de barras largo del dorso del DNI por un lector USB (de los que escriben y apretan Enter) o lo lee con la cámara del celular. Se completan solos el nombre, el DNI y la fecha de nacimiento; falta cargar el celular. Lee el formato nuevo y el viejo del DNI, y también lectores con el teclado en otra distribución (que escriben `"` en vez de `@`).
- **Consentimiento:** cuando los datos vienen del DNI, antes de guardar hay que marcar que el socio está de acuerdo. Se guarda la fecha de ese acuerdo. El número de trámite y el sexo no se guardan.
- Si ese DNI ya está cargado, abre la ficha del socio en lugar de duplicarlo. Dos socios no pueden tener el mismo DNI en un gimnasio.
- **Ingreso con DNI:** en Ingreso QR, el lector también acepta el DNI, o se puede escribir el número y Enter. Si no hay socio con ese DNI, ofrece darlo de alta.
- La cámara usa el lector propio del navegador cuando sabe leer este código (Chrome en Android). Si no, baja una sola vez la librería [ZXing](https://github.com/zxing-js/library) 0.21.3 (licencia Apache 2.0) desde jsDelivr, con verificación de integridad. Sin internet a jsDelivr, queda el lector USB o la carga a mano.

## Importar socios desde Excel
- En Socios > **Importar de Excel** (solo el dueño): se copian las columnas de la planilla con la fila de títulos y se pegan, o se sube un CSV. Reconoce Nombre (o Nombre y Apellido), Celular, DNI, Nacimiento, Vence, Plan, Debe, Mail y Notas. Nombre y Celular son obligatorias.
- Antes de cargar muestra cuántos socios entran y qué filas tienen un problema (sin celular, celular o DNI repetido, fecha que no se entiende). Si se corta a la mitad, volver a importar saltea los que ya están.
- Los importados no tienen clave para la app hasta que recepción les da una desde la ficha.

## Avisos en cadena
En Inicio, las listas de cuotas vencidas, por vencer, saldos y socios que dejaron de venir tienen **Avisar a todos**: abre el WhatsApp de cada socio con el mensaje ya escrito, uno atrás del otro. Los mensajes los manda el gimnasio desde WhatsApp. El celular recuerda a quién ya le avisó en los últimos 3 días para no repetir.

En Ingreso QR, cuando a un socio se le venció la cuota o debe plata, aparece **Cobrar con QR de Mercado Pago**: muestra el QR del link de pago para que lo escanee ahí mismo.

## Kiosco
Sección nueva para el dueño y recepción. El dueño carga cada producto con precio de venta, costo (opcional), cuántos hay y desde cuántos avisar.
- **Vender:** desde Kiosco o Recepción (también desde la tarjeta de un socio). Se tocan los productos con + y −, se elige cómo paga (efectivo, transferencia, tarjeta o QR de Mercado Pago) y, si se quiere, a qué socio. Descuenta el stock y queda en la caja del día con el rubro Kiosco. No deja vender más de lo que hay.
- **QR de Mercado Pago:** el cliente escanea y paga. La venta y el descuento de stock se registran cuando Mercado Pago confirma el pago.
- **Entró mercadería:** suma stock. Si se carga lo que se pagó, queda el gasto de Mercadería en la caja y se actualiza el costo por unidad. El dueño también puede restar (rotura, vencido) con motivo.
- **Avisos:** los productos que llegan al mínimo aparecen en Inicio y arriba en Kiosco. Kiosco muestra lo vendido hoy, la mercadería en el estante a costo y lo más vendido del mes con lo que dejó.
- **Caja:** nueva tarjeta de ingresos por concepto; al cerrar la caja dice cuánto efectivo entró por el kiosco. Anular una venta devuelve el stock.

## Importación y alta: arreglos
- Los celulares con +54 9, 011 15, 0351 15 y parecidos se guardan como 10 números, así el socio entra a la app con su celular de siempre y el WhatsApp sale bien.
- Los nombres como "GONZÁLEZ, Sofía" pasan a "Sofía González".
- Si un plan de la planilla no coincide con los de Configuración, la vista previa pregunta a qué plan corresponde.
- El botón de cobrar la cuota con QR en recepción aparece solo si el socio tiene plan.

### Cómo activarlo
Si la base ya existía, pegar en Supabase > SQL Editor > Run, en este orden: `migraciones/2026-12-18_qr_y_mercadopago.sql` (si todavía no se corrió), `migraciones/2026-12-28_dni_e_importacion.sql` después `migraciones/2026-12-28_kiosco.sql` y por último `migraciones/2026-12-30_videos_de_maquinas.sql`. Se pueden correr más de una vez y no borran datos. Para cobrar el kiosco con QR hay que volver a publicar la función `mp-checkout` (acepta el tipo de pago kiosco); `mp-webhook` no cambia.

## Librerías incluidas
- [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) 2.0.4 (licencia MIT, Kazuhiko Arase): dibuja los QR.
- [jsQR](https://github.com/cozmo/jsQR) 1.4.0 (licencia Apache 2.0, Cosmo Wolfe): lee QR cuando el navegador no trae lector propio.

## Reloj automático para entrenar
- En **Hoy**, debajo de las máquinas, el socio pone cuánto dura **cada serie**, el **descanso**, las **series por máquina** y el tiempo para **cambiar de máquina**. Queda guardado en su perfil para la próxima.
- Toca **Empezar con reloj** una sola vez: hay 10 segundos para prepararse y después el reloj alterna serie y descanso solo, y pasa a la máquina siguiente sin tocar nada. Suena y vibra en cada cambio, y hace tres pitidos cortos antes de que arranque cada serie.
- Cada serie se anota sola con las repeticiones y el peso que se ven en pantalla. Se corrigen con **Corregir series y repeticiones** o al terminar.
- Si la pantalla se apaga, al volver el reloj se pone al día. Donde el navegador lo permite, la pantalla no se apaga mientras corre.
- El interruptor **Reloj automático** apagado vuelve al modo anterior, con un botón por serie.

## Elegir músculos y portada

- El maniquí para elegir músculos ocupa casi toda la pantalla y se ve de a un lado por vez: arriba hay dos botones, "De frente" y "De espalda", con un numerito de cuántos músculos elegiste de cada lado.
- El toque es más tolerante: si el dedo cae cerca de un músculo (unos 30 píxeles), marca el más cercano. Al tocar vibra y avisa "Pecho: sumado" o "lo sacaste".
- Los músculos elegidos quedan abajo como botones rojos; tocando uno se saca. La lista completa sigue en "O elegí de la lista".
- La entrada tiene de nuevo la foto de portada que puso el dueño (embebida en el archivo como `PORTADA`), con el nombre del gimnasio encima y las pestañas "Soy socio" / "Soy del gimnasio".

## Progreso, plan del mes y videos de máquinas

- **Cómo vas mejorando** (Historial del socio): barras con las series de cada semana de las últimas 8, y el mejor peso de cada máquina desde la primera vez hasta la última, con una línea que muestra cómo subió.
- **Plan del mes** (pantalla Hoy): el mes se divide en 4 semanas que se repiten: 1 base, 2 más repeticiones (+2 por serie), 3 subir carga (+5%), 4 semana liviana (−15%). El peso de cada máquina ya viene puesto según la semana, a partir del mejor peso reciente sin contar las semanas livianas, así que mes a mes la carga sube. El socio lo puede apagar.
- **Video de cómo se usa cada máquina**: en el panel, Entrenamiento > cada máquina > "Subir video de cómo se usa". Se puede pegar un link (YouTube, Instagram, TikTok, Drive) o subir un video del celular de hasta 50 MB. El socio ve el botón "▶ Video" en sus máquinas de hoy y "▶ Ver cómo se usa" mientras entrena.
  - En la nube los archivos van al bucket público `gp-videos` por la función `video-subir` (hay que correr la migración del 30/12 y publicar la función). En modo prueba el video queda guardado solo en ese celular.

## Arreglos después de la simulación de un mes (30/12)
- Plan del mes: las 2 repeticiones de la semana 2 se suman una sola vez (se toma de base la última vez que no fue semana de más repeticiones), y la suba de peso de la semana 3 no se acumula entre entrenamientos del mismo mes.
- Cuotas: el socio sin cuota cargada aparece en Inicio en "Deben la cuota" (con su propio mensaje de WhatsApp, editable en Avisos) y ve un aviso en su app.
- Caja: si un gasto en efectivo supera lo que hay en la caja abierta, avisa; tocando Guardar de nuevo se guarda igual.
- Reloj: botón Pausa / Seguir; el descanso sube y baja de a 15 segundos; nueva pregunta de edad al empezar (menos de 50: 20 s de descanso, 50 a 64: 45 s, 65 o más: 1 min).
