# GymPro

App para gimnasios: un mismo sistema para varios gimnasios clientes.

## Archivos
- `gympro-nueva.html` — versión actual de la app (single-file).
- `publicar/index.html` — build lista para publicar (copia de la versión actual).
- `index.html` — versión anterior.
- `gympro_nube.sql` — esquema de la base de datos en la nube (para una base nueva, ya incluye QR y Mercado Pago).
- `migraciones/` — cambios para una base que ya está andando. Se pegan en orden en Supabase > SQL Editor.
- `supabase/functions/` — funciones del servidor para cobrar con Mercado Pago (`mp-checkout` y `mp-webhook`).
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
   ```
   `--no-verify-jwt` hace falta porque Mercado Pago llama al webhook sin sesión. Las dos funciones validan todo contra la base.
3. **Opcional:** `supabase secrets set APP_URL=https://dirección-de-la-app` si querés que después de pagar el socio vuelva siempre a esa dirección (si no, vuelve a la página desde donde pagó).
4. **Cada dueño de gimnasio** entra al panel > Configuración > Mercado Pago y pega el **Access Token de producción** de su cuenta: en mercadopago.com.ar/developers > Tus integraciones, crea una aplicación de Checkout Pro y copia el Access Token de producción (empieza con `APP_USR-`). La app le muestra estos mismos pasos. Para probar sin plata real se puede pegar uno de prueba (`TEST-`).

El token de cada gimnasio queda guardado en la base (tabla `gp_gym_secrets`), nunca vuelve a la app y solo lo leen las funciones del servidor. No hay ninguna clave de Mercado Pago en el repo.

### Cómo se protege
- El webhook no le cree al aviso: le vuelve a pedir el pago a Mercado Pago con el token del gimnasio y solo lo registra si está aprobado, en pesos, por el monto completo y es una orden de ese gimnasio. Si el aviso llega dos veces, la segunda no hace nada.
- Si el monto o la moneda no coinciden, la orden queda en estado `revisar` y no toca la cuota.
- Anular un movimiento de Mercado Pago en la caja no devuelve la plata: la devolución se hace desde Mercado Pago.

## Librerías incluidas
- [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) 2.0.4 (licencia MIT, Kazuhiko Arase): dibuja los QR.
- [jsQR](https://github.com/cozmo/jsQR) 1.4.0 (licencia Apache 2.0, Cosmo Wolfe): lee QR cuando el navegador no trae lector propio.
