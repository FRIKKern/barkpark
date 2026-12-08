defmodule BarkparkWeb.Studio.DateFormat do
  @moduledoc "Formats Studio dates with the workspace locale's month names."
  use Gettext, backend: BarkparkWeb.Gettext

  def strftime(date, format) do
    months = {
      gettext("Jan"),
      gettext("Feb"),
      gettext("Mar"),
      gettext("Apr"),
      gettext("May"),
      gettext("Jun"),
      gettext("Jul"),
      gettext("Aug"),
      gettext("Sep"),
      gettext("Oct"),
      gettext("Nov"),
      gettext("Dec")
    }

    Calendar.strftime(date, format, abbreviated_month_names: &elem(months, &1 - 1))
  end
end
