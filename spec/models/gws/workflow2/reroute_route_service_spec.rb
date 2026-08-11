require 'spec_helper'

describe Gws::Workflow2::RerouteRouteService, type: :model, dbscope: :example do
  let!(:site) { gws_site }
  let!(:admin) { gws_user }
  let!(:minimum_role) { create(:gws_role, cur_site: site, permissions: %w(use_gws_workflow2)) }
  let!(:user1) { create(:gws_user, group_ids: admin.group_ids, gws_role_ids: [ minimum_role.id ]) }
  let!(:user2) { create(:gws_user, group_ids: admin.group_ids, gws_role_ids: [ minimum_role.id ]) }
  let!(:user3) { create(:gws_user, group_ids: admin.group_ids, gws_role_ids: [ minimum_role.id ]) }
  let!(:user4) { create(:gws_user, group_ids: admin.group_ids, gws_role_ids: [ minimum_role.id ]) }
  let!(:form) { create(:gws_workflow2_form_application, cur_site: site, readable_setting_range: "public", state: "public") }
  let!(:column1) { create(:gws_column_text_field, cur_site: site, cur_form: form, input_type: "text") }
  let!(:item) do
    create(
      :gws_workflow2_file, cur_site: site, cur_user: admin, form: form,
      column_values: [ column1.serialize_value(unique_id) ],
      workflow_user_id: admin.id, workflow_state: "request", workflow_comment: unique_id,
      workflow_approvers: [
        { level: 1, user_type: Gws::User.name, user_id: user1.id, state: "request", comment: "" },
        { level: 2, user_type: Gws::User.name, user_id: user2.id, state: "pending", comment: "" }
      ],
      workflow_required_counts: Array.new(Gws::Workflow2::Route::MAX_APPROVERS) { false },
      workflow_circulations: [
        { level: 1, user_type: Gws::User.name, user_id: user3.id, state: "pending" }
      ],
      workflow_current_circulation_level: 1
    )
  end
  let(:cur_group) { admin.groups.site(site).first }

  before { SS::Notification.destroy_all }

  describe "#call" do
    it "replaces approval levels and resets states without notifications" do
      service = described_class.new(cur_site: site, cur_group: cur_group, cur_user: admin, item: item)
      service.attributes = {
        approvers: [
          { level: 1, user_type: Gws::User.name, user_id: user2.id },
          { level: 1, user_type: Gws::User.name, user_id: user3.id },
          { level: 2, user_type: Gws::User.name, user_id: user4.id }
        ],
        required_counts: [ 1, false, false, false, false ],
        approver_attachment_uses: %w(disabled enabled disabled disabled disabled),
        circulations: [
          { level: 1, user_type: Gws::User.name, user_id: user1.id }
        ],
        circulation_attachment_uses: %w(enabled disabled disabled)
      }

      expect(service.call).to be_truthy

      item.reload
      expect(item.workflow_state).to eq "request"
      expect(item.workflow_approvers).to include(
        { level: 1, user_type: Gws::User.name, user_id: user2.id, state: "request", comment: "" },
        { level: 1, user_type: Gws::User.name, user_id: user3.id, state: "request", comment: "" },
        { level: 2, user_type: Gws::User.name, user_id: user4.id, state: "pending", comment: "" }
      )
      expect(item.workflow_required_counts).to eq [ 1, false, false, false, false ]
      expect(item.workflow_approver_attachment_uses).to eq %w(disabled enabled disabled disabled disabled)
      expect(item.workflow_circulations).to include(
        { level: 1, user_type: Gws::User.name, user_id: user1.id, state: "pending", comment: "" }
      )
      expect(item.workflow_current_circulation_level).to eq 0
      expect(SS::Notification.count).to eq 0
    end

    it "rejects files that have a completed approval level" do
      item.workflow_approvers = [
        { level: 1, user_type: Gws::User.name, user_id: user1.id, state: "approve", comment: "" },
        { level: 2, user_type: Gws::User.name, user_id: user2.id, state: "request", comment: "" }
      ]
      item.save!

      service = described_class.new(cur_site: site, cur_group: cur_group, cur_user: admin, item: item)
      service.attributes = {
        approvers: [
          { level: 1, user_type: Gws::User.name, user_id: user3.id }
        ],
        required_counts: [ false, false, false, false, false ],
        approver_attachment_uses: [],
        circulations: [],
        circulation_attachment_uses: []
      }

      expect(service.call).to be_falsey
      expect(service.errors.full_messages).to include I18n.t("gws/workflow2.errors.messages.reroute_route_completed_level")
    end
  end
end
