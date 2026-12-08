ENV["FAKE_SLACK"] = "1"
require "test_helper"

# Capybara 3.40 (the latest) resets storage for origin "*", which Chrome 158+
# rejects. Clear cookies and the app's own origin instead.
module ChromeStorageReset
  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    origin = Capybara.current_session.server&.base_url
    super(cmd, params.merge(origin:)) if origin
  end
end
Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageReset)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1000 ]

  setup { WebMock.disable_net_connect!(allow_localhost: true, allow: [ "chromedriver.storage.googleapis.com", /googlechromelabs/ ]) }
end
