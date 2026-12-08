require "test_helper"

class ChannelTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  setup do
    @workspace = workspaces(:acme)
    @kev = users(:kev)
  end

  def design = @workspace.channels.find_or_create_by!(slack_channel_id: "CDESIGN") { it.name = "design"; it.num_members = 3 }

  test "roster sync mirrors public channels by name and size, and drops archived ones" do
    gone = @workspace.channels.create!(slack_channel_id: "COLD", name: "old", num_members: 1)
    stub_slack("users.list", ok: true, members: [ slack_user("UKEV", name: "Kev", tz: "America/Los_Angeles") ])
    stub_slack("conversations.list", ok: true, channels: [ { id: "CDESIGN", name: "design", num_members: 3 } ])

    @workspace.sync_roster!
    assert_equal [ [ "design", 3 ] ], @workspace.channels.pluck(:name, :num_members)
    assert_not Channel.exists?(gone.id)
  end

  test "roster sync loads members of channels shared with other orgs, about daily" do
    stub_slack("users.list", ok: true, members: [ slack_user("UKEV", name: "Kev", tz: "America/Los_Angeles") ])
    stub_slack("conversations.list", ok: true, channels: [ { id: "CDESIGN", name: "design", num_members: 3 },
                                                           { id: "CSHARED", name: "partner", num_members: 5, is_ext_shared: true } ])
    assert_enqueued_jobs(1, only: SyncChannelMembersJob) { @workspace.sync_roster! }

    @workspace.channels.find_by!(name: "partner").update!(members_synced_at: 1.hour.ago)
    assert_no_enqueued_jobs(only: SyncChannelMembersJob) { @workspace.sync_roster! }
  end

  test "without channels:read, the channel list is left alone" do
    design
    stub_slack("users.list", ok: true, members: [ slack_user("UKEV", name: "Kev", tz: "America/Los_Angeles") ])
    assert @workspace.sync_roster!
    assert_equal 1, @workspace.channels.count
  end

  test "a channel's members load the first time its board is opened, then refresh in the background" do
    stub_slack("conversations.members", ok: true, members: %w[UKEV UNOOR UNOBODY])
    stub_slack("users.info", ok: false, error: "user_not_found")
    design.ensure_members!(token_user: @kev)
    assert_equal [ "Kev", "Noor Aziz" ], design.reload.members.map(&:name).sort
    assert_not design.members_stale?

    travel 10.minutes do
      assert_enqueued_with(job: SyncChannelMembersJob) { design.ensure_members!(token_user: @kev) }
    end
  end

  test "people from other orgs in a shared channel are looked up and shown on its board only" do
    stub_slack("conversations.members", ok: true, members: %w[UKEV UPARTNER])
    stub_request(:post, "https://slack.com/api/users.info").with(body: hash_including("user" => "UPARTNER"))
      .to_return(body: { ok: true, user: slack_user("UPARTNER", name: "Sam Partner", tz: "Europe/London", team_id: "TOTHER") }.to_json,
                 headers: { "Content-Type" => "application/json" })

    design.ensure_members!(token_user: @kev)
    partner = @workspace.members.find_by!(slack_user_id: "UPARTNER")
    assert partner.outside? && partner.guest?
    assert_equal "Europe/London", partner.tz
    assert_includes Board.from_channel(@kev, design).members, partner
    assert_not_includes Board.everyone(@kev).members, partner
    assert_not_includes @workspace.members.colleagues, partner
  end

  test "outside people are refreshed after a day, not on every sync" do
    stub_slack("conversations.members", ok: true, members: %w[UPARTNER])
    info = stub_slack("users.info", ok: true, user: slack_user("UPARTNER", name: "Sam", tz: "Europe/London", team_id: "TOTHER"))

    design.refresh_members!("xoxp")
    design.refresh_members!("xoxp")
    assert_requested info, times: 1

    travel 25.hours do
      stub_slack("users.info", ok: true, user: slack_user("UPARTNER", name: "Sam", tz: "America/Denver", team_id: "TOTHER"))
      design.refresh_members!("xoxp")
      assert_equal "America/Denver", @workspace.members.find_by!(slack_user_id: "UPARTNER").tz
    end
  end

  test "someone Slack won't describe is left out without failing the channel" do
    stub_slack("conversations.members", ok: true, members: %w[UKEV UGONE])
    stub_slack("users.info", ok: false, error: "user_not_found")
    design.refresh_members!("xoxp")
    assert_equal [ "Kev" ], design.reload.members.map(&:name)
    assert_not @workspace.members.exists?(slack_user_id: "UGONE")
  end

  test "my own channels come from my token, among channels we know" do
    design
    stub_slack("users.conversations", ok: true, channels: [ { id: "CDESIGN" }, { id: "CUNKNOWN" } ])
    SyncMyChannelsJob.perform_now(@kev)
    assert_equal [ "design" ], members(:kev).channels.pluck(:name)
    assert_not @kev.reload.channels_stale?
  end

  test "leaving Slack removes someone from every channel" do
    design.channel_memberships.create!(member: members(:noor))
    members(:noor).depart!
    assert_empty design.reload.members
  end
end
