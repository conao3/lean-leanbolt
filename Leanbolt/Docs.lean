import Lean.Data.Json

namespace Leanbolt

/-- Documentation front end. A custom renderer receives the unescaped title and spec URL. -/
inductive DocsUI where
  | swagger
  | redoc
  | scalar
  | custom (render : String → String → String)

structure Docs where
  path : String
  ui : DocsUI

def Docs.swagger (path : String := "/docs") : Docs := ⟨path, .swagger⟩
def Docs.redoc (path : String := "/redoc") : Docs := ⟨path, .redoc⟩
def Docs.scalar (path : String := "/scalar") : Docs := ⟨path, .scalar⟩
def Docs.custom (path : String) (render : String → String → String) : Docs :=
  ⟨path, .custom render⟩

private def escapeHtml (s : String) : String :=
  String.join (s.toList.map fun
    | '&' => "&amp;"
    | '<' => "&lt;"
    | '>' => "&gt;"
    | '"' => "&quot;"
    | '\'' => "&#39;"
    | c => c.toString)

/-- JSON leaves `<` intact, so `</script>` in a literal would otherwise end the script element. -/
private def jsString (s : String) : String :=
  (Lean.Json.str s).compress.replace "<" "\\u003c"

private def cdn (file integrity : String) : String :=
  s!"\"https://cdn.jsdelivr.net/npm/{file}\" integrity=\"{integrity}\" crossorigin=\"anonymous\""

private def page (title body : String) (head : String := "") : String :=
  s!"<!DOCTYPE html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">
<title>{escapeHtml title}</title>
<link rel=\"icon\" href=\"data:,\">
<style>body \{ margin: 0 }</style>
{head}</head>
<body>
{body}
</body>
</html>
"

private def swaggerPage (title specUrl : String) : String :=
  let css := cdn "swagger-ui-dist@5.36.0/swagger-ui.css"
    "sha384-z/AtSaOHGn5MJ5auAHXUypohywlIWLBZo1jeGmhdpVIbCnFhxAH92cwdV41oyINc"
  let js := cdn "swagger-ui-dist@5.36.0/swagger-ui-bundle.js"
    "sha384-fUpRgC19yPykTqzdrUbdAg8NTiu16NEKf9U12J+IJWCg8/1mEI8f2+PEIz60Wyd+"
  page title (head := s!"<link rel=\"stylesheet\" href={css}>\n") s!"<div id=\"swagger-ui\"></div>
<script src={js}></script>
<script>
SwaggerUIBundle(\{
  url: {jsString specUrl},
  dom_id: \"#swagger-ui\",
  deepLinking: true,
  validatorUrl: null
});
</script>"

private def redocPage (title specUrl : String) : String :=
  let js := cdn "redoc@3.4.2/bundles/redoc.standalone.js"
    "sha384-1KVnbECiaS0hgly5W5c0WSz8Lhq3/yfC25R+7iZeq6PMvSFVubjVkWUwkvkYGMzZ"
  page title s!"<redoc spec-url=\"{escapeHtml specUrl}\" disable-telemetry=\"true\"></redoc>
<script type=\"module\" src={js}></script>"

private def scalarPage (title specUrl : String) : String :=
  let js := cdn "@scalar/api-reference@1.89.0/dist/browser/standalone.js"
    "sha384-xe2T/vWpnA8/GyHv6E94/qAF/Ajwj9UzVI2Q5fRon0voFzu5RRIIc+3+XDsFp5zB"
  page title s!"<div id=\"app\"></div>
<script src={js}></script>
<script>
Scalar.createApiReference(\"#app\", \{
  url: {jsString specUrl},
  telemetry: false,
  showDeveloperTools: \"never\",
  agent: \{ disabled: true },
  mcp: \{ disabled: true }
});
</script>"

def DocsUI.render (ui : DocsUI) (title specUrl : String) : String :=
  match ui with
  | .swagger => swaggerPage title specUrl
  | .redoc => redocPage title specUrl
  | .scalar => scalarPage title specUrl
  | .custom render => render title specUrl

end Leanbolt
