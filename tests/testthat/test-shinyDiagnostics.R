test_that("basic working example with one cohort", {

  skip_on_cran()

  # empty result - should still work without error
  expect_no_error(
    shinyDiagnostics(result = omopgenerics::emptySummarisedResult(),
                     directory = tempdir())
    )

  # with results
  cdm_local <- omock::mockCdmReference() |>
    omock::mockPerson(nPerson = 100) |>
    omock::mockObservationPeriod() |>
    omock::mockConditionOccurrence() |>
    omock::mockDrugExposure() |>
    omock::mockObservation() |>
    omock::mockMeasurement() |>
    omock::mockVisitOccurrence() |>
    omock::mockProcedureOccurrence() |>
    omock::mockCohort(name = "my_cohort", numberCohorts = 2)

  db <- DBI::dbConnect(duckdb::duckdb())
  cdm <- CDMConnector::copyCdmTo(con = db, cdm = cdm_local,
                                 schema ="main", overwrite = TRUE)

  my_result_cohort_diag <- cdm$my_cohort |>
    phenotypeDiagnostics(populationDiagnostics = list("populationSample" = 10000))

  expect_no_error(shinyDiagnostics(my_result_cohort_diag,
                                   directory = tempdir()))

  expect_error(shinyDiagnostics(my_result_cohort_diag,
               directory = tempdir(),
               expectationsDir = 0))

  my_results1 <- omopgenerics::newSummarisedResult(my_result_cohort_diag,
                                                   settings = my_result_cohort_diag |>
                                                     omopgenerics::settings() |>
                                                     dplyr::mutate("phenotyper_version" = "0"))

  expect_warning(shinyDiagnostics(my_results1, tempdir(), open = FALSE))
})

test_that("only one diagnostic", {

  skip_on_cran()
  CDMConnector::requireEunomia()
  con <- DBI::dbConnect(duckdb::duckdb(), CDMConnector::eunomiaDir())
  cdm <- CDMConnector::cdmFromCon(con = con,
                                  cdmName = "Eunomia Synpuf",
                                  cdmSchema   = "main",
                                  writeSchema = "main")

  cdm$new_cohort <- CohortConstructor::conceptCohort(cdm, conceptSet = list("concept" = 40481087L), name = "new_cohort")

  # examples with single diagnostics ----
  result <- databaseDiagnostics(cdm$new_cohort)
  expect_no_error(shinyDiagnostics(result, directory = tempdir()))

  result <- codelistDiagnostics(cdm$new_cohort)
  expect_warning(shinyDiagnostics(result, directory = tempdir()))

  result <- cohortDiagnostics(cdm$new_cohort, cohortSurvival = FALSE)
  expect_warning(shinyDiagnostics(result, directory = tempdir()))

  result <- populationDiagnostics(cdm$new_cohort, populationSample = 10000)
  expect_no_error(shinyDiagnostics(result, directory = tempdir()))
})

test_that("llm integration", {
  skip_on_cran()
  skip_on_ci()
  skip_if_not_installed("ellmer")

  chat <- ellmer::chat_ollama(
    model = "MedGemma:4b"
  )

  # Create a code lists
  codes <- list("warfarin" = c(1310149L, 40163554L),
                "morphine" = c(1110410L, 35605858L, 40169988L),
                "asthma" = c(1110410L, 35605858L, 40169988L),
                "ankle_sprain" = c(81151, 40479768L),
                "ankle_fracture" = c(4059173L,81151L, 1310149L)) # erroneous code
  cdm <- omock::mockCdmFromDataset(source = "duckdb")
  cdm$my_cohort <- CohortConstructor::conceptCohort(cdm = cdm,
                                                    conceptSet = codes,
                                                    exit = "event_end_date",
                                                    name = "my_cohort")
  res <- phenotypeDiagnostics(cdm$my_cohort)

  cd <- draftClinicalDescription(chat, name = names(codes))
  code_review <- reviewCohortConcepts(chat = chat,
                                      cohortConcepts = res,
                                      clinicalDescription = cd)
  expectations <- getCohortExpectations(chat = chat,
                                        phenotypes = res,
                                        outputDir = tempdir())


  shinyDiagnostics(result = res,
                   expectations = expectations,
                   clinicalDescriptions = cd,
                   directory = tempdir())



})

test_that("measurement summary plot renders without unused arguments or invalid y selection", {
  skip_on_cran()
  skip_if_not_installed("shiny")
  skip_if_not_installed("shinyWidgets")
  skip_if_not_installed("ggplot2")
  skip_if_not_installed("here")
  skip_if_not_installed("qs2")
  skip_if_not_installed("callr")

  cdm_local <- omock::mockCdmReference() |>
    omock::mockPerson(nPerson = 50, seed = 1) |>
    omock::mockObservationPeriod(seed = 1) |>
    omock::mockMeasurement(seed = 1) |>
    omock::mockCohort(name = "my_cohort", numberCohorts = 1, seed = 1)

  db <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE), add = TRUE)
  cdm <- CDMConnector::copyCdmTo(con = db, cdm = cdm_local,
                                 schema = "main", overwrite = TRUE)

  meas_concept <- cdm$measurement |>
    dplyr::distinct(.data$measurement_concept_id) |>
    utils::head(1) |>
    dplyr::pull("measurement_concept_id")
  cdm$my_cohort <- cdm$my_cohort |>
    addCodelistAttribute(codelist = list("meas_code" = meas_concept),
                         cohortName = "cohort_1")

  res <- suppressWarnings(
    codelistDiagnostics(cdm$my_cohort,
                        measurementDiagnostics = TRUE,
                        orphanCodeUse = FALSE,
                        cohortCodeUse = FALSE)
  )

  app_parent_dir <- tempfile("shiny_meas_")
  dir.create(app_parent_dir)
  on.exit(unlink(app_parent_dir, recursive = TRUE), add = TRUE)

  suppressWarnings(
    shinyDiagnostics(result = res, directory = app_parent_dir, open = FALSE)
  )
  app_dir <- file.path(app_parent_dir, "PhenotypeRShiny")

  # Extract default selected and choices for measurement_summary_y from ui.R
  ui_exprs <- parse(file.path(app_dir, "ui.R"))
  find_picker_args <- function(expr, target_id) {
    if (!is.call(expr)) return(NULL)
    fn_name <- paste(deparse(expr[[1]]), collapse = "")
    if (grepl("pickerInput$", fn_name)) {
      args <- as.list(expr)[-1]
      if (!is.null(args$inputId) && identical(args$inputId, target_id)) {
        return(args)
      }
    }
    for (i in seq_along(expr)) {
      found <- find_picker_args(expr[[i]], target_id)
      if (!is.null(found)) return(found)
    }
    NULL
  }

  y_args <- NULL
  for (ex in ui_exprs) {
    y_args <- find_picker_args(ex, "measurement_summary_y")
    if (!is.null(y_args)) break
  }
  expect_false(is.null(y_args))

  ui_y_selected <- eval(y_args$selected, envir = baseenv())
  ui_y_choices <- eval(y_args$choices, envir = baseenv())
  expect_true(all(ui_y_selected %in% ui_y_choices))

  plot_check <- callr::r(
    function(app_dir, ui_y_selected, pkg_dir) {
      if (!dir.exists(file.path(pkg_dir, "Meta")) &&
          requireNamespace("pkgload", quietly = TRUE)) {
        pkgload::load_all(pkg_dir, quiet = TRUE)
      }
      setwd(app_dir)
      app_env <- new.env(parent = globalenv())
      suppressWarnings({
        source("global.R", local = app_env)
        source("server.R", local = app_env)
      })
      environment(app_env$server) <- app_env

      plot_check <- NULL
      shiny::testServer(app_env$server, {
        session$flushReact()
        shared_cdm_names("mock database")
        shared_cohort_names("cohort_1")
        session$setInputs(
          measurement_summary_y = ui_y_selected,
          measurement_summary_plottype = "boxplot",
          measurement_summary_colour = "codelist_name",
          measurement_summary_facet = "cdm_name",
          updateMeasurementCodeUse = 1
        )
        session$flushReact()

        p_default <- getPlotMeasurementSummary()
        b_default <- ggplot2::ggplot_build(p_default)

        session$setInputs(
          measurement_summary_y = "measurements_per_subject",
          measurement_summary_plottype = "densityplot"
        )
        session$flushReact()

        p_density <- getPlotMeasurementSummary()
        b_density <- ggplot2::ggplot_build(p_density)

        plot_check <<- list(
          default_is_ggplot = inherits(p_default, "ggplot"),
          default_panels = length(b_default$layout$panel_params),
          density_is_ggplot = inherits(p_density, "ggplot"),
          density_panels = length(b_density$layout$panel_params)
        )
      })
      plot_check
    },
    args = list(
      app_dir = app_dir,
      ui_y_selected = ui_y_selected,
      pkg_dir = find.package("PhenotypeR")
    )
  )

  expect_true(plot_check$default_is_ggplot)
  expect_gte(plot_check$default_panels, 1L)
  expect_true(plot_check$density_is_ggplot)
  expect_gte(plot_check$density_panels, 1L)
})
