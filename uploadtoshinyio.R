# Deploy the app to shinyapps.io. Credentials live in the git-ignored
# secrets.yaml (shinyapps: name / token / secret). Deployment records for this
# machine are written to rsconnect/shinyapps.io/atlantabg/ (also git-ignored).
library(rsconnect)

# Which shinyapps.io app to update. Defaults to the test app; pass another
# name to deploy elsewhere once the test deployment has been checked:
#   Rscript uploadtoshinyio.R          # GAMMA_dev2 (testing)
#   Rscript uploadtoshinyio.R GAMMA    # the primary public app
args <- commandArgs(trailingOnly = TRUE)
app_name <- if (length(args) >= 1) args[[1]] else "GAMMA_dev2"
message("Deploying to shinyapps.io app: ", app_name)

creds <- yaml::read_yaml("secrets.yaml")
rsconnect::setAccountInfo(
  name   = creds$shinyapps$name,
  token  = creds$shinyapps$token,
  secret = creds$shinyapps$secret
)

rsconnect::deployApp(
  appDir      = getwd(),
  appName     = app_name,
  account     = "atlantabg",
  server      = "shinyapps.io",
  forceUpdate = TRUE
)
