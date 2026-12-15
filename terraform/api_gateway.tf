variable "backend_domain" {
  description = "Dominio HTTPS actual del BFF/Caddy en EC2"
  type        = string
  default     = "https://digitalfix.duckdns.org"
}

variable "frontend_origin" {
  description = "URL del frontend para CORS"
  type        = string
  default     = "https://digitalfix.duckdns.org"
}

variable "azure_tenant_id" {
  description = "Tenant ID de Microsoft Entra ID (cargado desde terraform.tfvars)"
  type        = string
}

variable "azure_client_id" {
  description = "Client ID de la App Registration en Microsoft Entra ID (cargado desde terraform.tfvars)"
  type        = string
}

# 1. Instancia HTTP API en AWS API Gateway (Indicador 1 - 7%)
resource "aws_apigatewayv2_api" "digitalfix_gw" {
  name          = "digitalfix-gateway"
  protocol_type = "HTTP"

  # CORS para el Frontend Angular (Indicador 3 - 9%)
  cors_configuration {
    allow_origins = [
      var.frontend_origin,
      "https://digital-fix-cl.duckdns.org",
      "https://portal-digital-fix.duckdns.org",
      "http://localhost:4200"
    ]
    allow_methods = ["GET", "POST", "PUT", "DELETE", "PATCH", "OPTIONS"]
    allow_headers = ["authorization", "content-type", "accept", "origin", "x-requested-with"]
    max_age       = 300
  }
}

# 2. Integración HTTP URI hacia el BFF detrás de Caddy en EC2 (Indicador 2 - 9%)
resource "aws_apigatewayv2_integration" "bff_proxy" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  integration_uri    = "${var.backend_domain}/{proxy}"
}

# Integración para rutas exactas sin {proxy+} (conserva el path original)
resource "aws_apigatewayv2_integration" "bff_exact" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  integration_uri    = var.backend_domain

  request_parameters = {
    "overwrite:path" = "$request.path"
  }
}

# 3. Authorizer JWT con Microsoft Entra ID (Indicador 4 - 10%)
resource "aws_apigatewayv2_authorizer" "entra_id" {
  api_id           = aws_apigatewayv2_api.digitalfix_gw.id
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  name             = "entra-id-jwt-authorizer"

  jwt_configuration {
    issuer   = "https://login.microsoftonline.com/${var.azure_tenant_id}/v2.0"
    audience = [var.azure_client_id, "api://${var.azure_client_id}"]
  }
}

# 4A. Ruta principal protegida con Entra ID (todo lo que no tenga ruta pública explícita)
resource "aws_apigatewayv2_route" "protected_proxy" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "ANY /{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.bff_proxy.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.entra_id.id
}

# 4B. Rutas abiertas (sin Entra ID) para health-check, portal público, vitrina y auth de técnicos
resource "aws_apigatewayv2_route" "health_check" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "GET /actuator/health"
  target             = "integrations/${aws_apigatewayv2_integration.bff_exact.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "public_endpoints" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "ANY /api/v1/public/{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.bff_proxy.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "tecnico_auth" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "ANY /api/v1/auth/tecnico/{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.bff_proxy.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "public_servicios" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "GET /api/servicios"
  target             = "integrations/${aws_apigatewayv2_integration.bff_exact.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "public_repuestos" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "GET /api/catalog/repuestos"
  target             = "integrations/${aws_apigatewayv2_integration.bff_exact.id}"
  authorization_type = "NONE"
}

# Preflight CORS: sin esta ruta, OPTIONS cae en "ANY /{proxy+}" y el Authorizer
# responde 401 (el navegador no envía token en el preflight) -> error CORS en Angular.
# Con cors_configuration activo, API Gateway responde el preflight por sí mismo.
resource "aws_apigatewayv2_route" "cors_preflight" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "OPTIONS /{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.bff_proxy.id}"
  authorization_type = "NONE"
}

# Regiones y comunas: el BFF las sirve sin token (formulario del portal de clientes)
resource "aws_apigatewayv2_route" "public_regiones" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "GET /api/regiones"
  target             = "integrations/${aws_apigatewayv2_integration.bff_exact.id}"
  authorization_type = "NONE"
}

resource "aws_apigatewayv2_route" "public_regiones_proxy" {
  api_id             = aws_apigatewayv2_api.digitalfix_gw.id
  route_key          = "GET /api/regiones/{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.bff_exact.id}"
  authorization_type = "NONE"
}

# 5. Stage por defecto ($default) con auto-deploy
resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.digitalfix_gw.id
  name        = "$default"
  auto_deploy = true
}

output "api_gateway_invoke_url" {
  description = "URL base para pegar en environment.ts (bffUrl) del Frontend"
  value       = aws_apigatewayv2_stage.default.invoke_url
}

