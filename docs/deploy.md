# Despliegue con Compose y GitHub Actions

`compose.deploy.yml` crea el proyecto Docker `cleanarquitecture-deploy` con tres
servicios: MySQL 8.4, Spring Boot con Java 17 y Nginx. Solo Nginx publica un puerto,
en `127.0.0.1:8097`. La base de datos usa el volumen con nombre
`cleanarquitecture-deploy_mysql-data`. No se modifica `server-java`, sus puertos,
el Compose anterior ni los otros proyectos de Docker.

El Dockerfile anterior (`demo/dockerfile`) compila dentro de la imagen. El nuevo
`deploy/Dockerfile` solo copia `deploy/artifact/demo.jar`: **el JAR que pasó las
pruebas es el mismo que se despliega**, sin volver a compilarlo en Docker.
Nginx incluye su configuración dentro de una imagen propia, sin bind mounts al
checkout del runner. Conserva el puerto externo mediante `Host $http_host`; MySQL y backend
no publican puertos en Windows. Los healthchecks ordenan el arranque y comprueban
la conexión de la aplicación con la base de datos.

## Probar localmente desde PowerShell

Desde la raíz del repositorio:

```powershell
Copy-Item .env.deploy.example .env.deploy
notepad .env.deploy
```

Reemplazá las dos contraseñas de ejemplo. `.env.deploy` está excluido de Git.
Luego ejecutá:

```powershell
$env:JAVA_HOME = 'C:\Users\herma\.jdks\ms-17.0.18'
Push-Location demo
.\gradlew.bat clean test bootJar
if ($LASTEXITCODE -ne 0) { Pop-Location; throw 'Fallaron las pruebas o la compilación' }
Pop-Location
New-Item -ItemType Directory -Force deploy/artifact | Out-Null
Copy-Item demo/build/libs/demo-0.0.1-SNAPSHOT.jar deploy/artifact/demo.jar
$jarHash = (Get-FileHash deploy/artifact/demo.jar -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content deploy/artifact/demo.jar.sha256 "$jarHash  demo.jar" -Encoding ascii
docker compose --env-file .env.deploy -f compose.deploy.yml config --quiet
.\scripts\Deploy.ps1 -EnvFile .env.deploy
```

El script verifica el SHA-256, construye la imagen de ejecución, espera los
healthchecks y comprueba `GET /api/persons/all` a través de Nginx. También verifica
que Swagger anuncie el origen correcto. Las pruebas MySQL necesitan Docker con
contenedores Linux. La suite existente contiene dos pruebas deshabilitadas con
`@Disabled`; el workflow conserva ese comportamiento.

- Interfaz: <http://localhost:8097/>
- Swagger: <http://localhost:8097/swagger-ui.html>
- Personas: <http://localhost:8097/api/persons/all>

Los datos nuevos no se copian de la base del despliegue manual. Para detener solo
este despliegue: `docker compose --env-file .env.deploy -f compose.deploy.yml down`.
El volumen se conserva. **No agregues `--volumes` si querés conservar sus datos.**
Las variables `MYSQL_*` inicializan una base nueva; cambiar las contraseñas en
el archivo o en los secrets no cambia las cuentas de un volumen ya inicializado.
Para rotarlas, actualizá primero las cuentas MySQL y luego los valores del despliegue.

## Runner Ubuntu separado y persistente

`compose.runner.yml` es un proyecto independiente de la aplicación. Su contenedor
Ubuntu 24.04 tiene el runner oficial, Git, Python y el cliente Docker con Compose.
No ejecuta un daemon Docker: monta `/var/run/docker.sock` para administrar el mismo
motor Docker Desktop que usa Windows. No se necesita Docker-in-Docker ni modo
`privileged`. El socket da acceso de administración a ese motor; por eso el
workflow solo recibe pushes a `main` y no ejecuta pull requests en este runner.

El volumen **`cleanarquitecture-runner-state`**, montado en `/runner`, conserva
`.runner`, `.credentials`, actualizaciones y `_work`. El registro no está en la
imagen ni en la capa escribible del contenedor. No se desregistra al detenerlo.
No borres ese volumen ni uses `down --volumes` si querés conservar su identidad.
La imagen verifica el SHA-256 de la distribución oficial del runner.
`RUNNER_MANUALLY_TRAP_SIG=1` reenvía la señal de parada al listener para que cierre
su sesión de GitHub antes de recrear el contenedor. Si una parada anterior fue
abrupta, GitHub puede retener esa sesión unos minutos; el runner reintenta solo,
sin cambiar el registro ni necesitar otro token.

Registro inicial, una sola vez, desde PowerShell en la raíz del repositorio:

```powershell
docker compose -f compose.runner.yml build
```

En GitHub, abrí **Settings → Actions → Runners → New self-hosted runner → Linux / x64**.
Copiá el token temporal del comando de configuración, sin guardarlo en archivos.

```powershell
$runnerToken = Read-Host 'Token temporal de registro' -AsSecureString
$env:RUNNER_REGISTRATION_TOKEN = [Net.NetworkCredential]::new('', $runnerToken).Password
try {
    docker compose -f compose.runner.yml run --rm -e RUNNER_REGISTRATION_TOKEN runner register
    if ($LASTEXITCODE -ne 0) { throw 'Falló el registro' }
} finally {
    Remove-Item Env:RUNNER_REGISTRATION_TOKEN -ErrorAction SilentlyContinue
    $runnerToken = $null
}
docker compose -f compose.runner.yml up -d
docker compose -f compose.runner.yml logs --tail 30
```

El nombre es `cleanarquitecture-ubuntu`, con etiquetas `self-hosted`, `Linux`,
`X64`, `cleanarquitecture-deploy`. El token solo se usa en el contenedor temporal
de registro y no se entrega al servicio permanente. No se guarda un PAT en la
imagen ni en Compose. Después debe aparecer **Online / Idle** y `Listening for Jobs`.
Docker Desktop debe estar encendido usando contenedores Linux. En Docker Desktop
el grupo del socket suele ser `0`; en otro host ajustá `DOCKER_SOCKET_GID` al GID
de `/var/run/docker.sock` para que el usuario no-root del runner pueda usarlo.

Un único job `test-and-deploy` corre en el runner Ubuntu. Instala Java 17 con
`setup-java` y usa el mismo motor Docker para las pruebas MySQL. En Docker Desktop se configura
`TESTCONTAINERS_HOST_OVERRIDE=host.docker.internal` para acceder a los puertos de
los contenedores de prueba desde el runner. Solo si las pruebas pasan, el mismo
job copia el JAR generado, calcula su SHA-256 y llama a `bash scripts/Deploy.sh`.
No vuelve a compilar ni depende del almacenamiento de artifacts de GitHub.
Los informes HTML/XML se conservan en `/runner/reports/<GITHUB_RUN_ID>` del volumen
y el resumen de resultados se publica en la página de la ejecución.
Verifica el checksum antes de
construir y lo compara con `/app/demo.jar` después de desplegar. El GET se ejecuta
a través de Nginx con el encabezado público `Host: localhost:8097`: `localhost`
dentro del runner identifica al runner, no al host Windows. Desde Windows se
puede comprobar directamente `http://localhost:8097/api/persons/all`.

## Secrets y primer push

En **Settings → Secrets and variables → Actions**, creá:

- Secret `DEPLOY_MYSQL_PASSWORD`.
- Secret `DEPLOY_MYSQL_ROOT_PASSWORD`.
- Variable opcional `DEPLOY_PORT` (predeterminado: `8097`).

Si el volumen se inicializó durante la prueba local, usá en los secrets las mismas
contraseñas de `.env.deploy`. No subas ese archivo ni los JAR a Git.
El runner debe estar **Online / Idle**. Solo un `push` a `main` activa el workflow;
no se ejecuta para pull requests. Los secrets solo se entregan al paso de despliegue.
Los despliegues se serializan para evitar que dos ejecuciones cambien el mismo
proyecto a la vez. Limitá quién puede hacer push a `main`, porque ese código se
ejecutará en tu máquina con el usuario del runner.

El remoto del repositorio nuevo es `grupo`: `git push grupo main`.

## Prueba de persistencia y redespliegue

Después de un primer workflow exitoso:

1. Anotá el ID del runner en GitHub y los IDs de los contenedores.
2. Recreá el runner con `docker compose -f compose.runner.yml up -d --force-recreate`.
   Debe reconectar con el mismo ID sin ejecutar `register` ni pedir otro token.
3. Recreá solo Spring Boot con la imagen del último commit desplegado:

```powershell
$env:APP_IMAGE_TAG = git rev-parse HEAD
docker compose --env-file .env.deploy -f compose.deploy.yml up -d --force-recreate --no-deps backend
Remove-Item Env:APP_IMAGE_TAG
```

4. Hacé otro commit y `git push grupo main`. Debe ejecutar las pruebas y el paso
   de despliegue en el mismo runner, cambiar el contenedor backend a la nueva etiqueta
   del commit y conservar el volumen de MySQL y el registro del runner.
5. Verificá el job en verde, GET HTTP 200 por Nginx y coincidencia del SHA-256.

Verificación del 28/11/2026: la [ejecución inicial exitosa](https://github.com/MRHELLBOY-DC/cleanarquitecture/actions/runs/46195646698)
ejecutó 94 pruebas (0 fallos, 2 deshabilitadas) y desplegó por Nginx. Después se
recrearon ambos contenedores:

| Componente | Antes | Después de recrearlo |
|---|---|---|
| Contenedor Spring Boot | `47a3456ec570` | `666c9914d1b8` |
| Contenedor runner | `2f3fd5d0098b` | `a49e96cb6d10` |
| ID del runner en GitHub | `2` | `2` |

El runner conservó su registro en `cleanarquitecture-runner-state` y reconectó
sin solicitar otro token. El push de esta documentación dispara la comprobación
de redespliegue posterior a esa recreación; su resultado queda en el historial
de Actions del repositorio.

Para mostrar la identidad persistente del runner sin exponer sus credenciales:

```powershell
docker compose -f compose.runner.yml exec -T runner jq '.agentId,.agentName' /runner/.runner
```

Los reportes de cada ejecución permanecen en el volumen aunque se reemplace el
contenedor. Por ejemplo, para recuperar el informe de la ejecución inicial:

```powershell
docker compose -f compose.runner.yml cp runner:/runner/reports/46195646698 ./runner-report-initial
```

Si GitHub informa que la cuenta está bloqueada por facturación, verificá el estado
de Actions en la configuración de la cuenta. El runner puede estar registrado y
conectado aunque GitHub no permita iniciar workflows; no equivale a un despliegue
exitoso por push.

Referencias: [registro del runner](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners),
[orden de arranque de Compose](https://docs.docker.com/compose/how-tos/startup-order/).
