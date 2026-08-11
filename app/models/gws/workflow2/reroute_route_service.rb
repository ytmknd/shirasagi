class Gws::Workflow2::RerouteRouteService
  include ActiveModel::Model
  include ActiveModel::Attributes

  PERMIT_PARAMS = [
    approvers: %i[_id level user_type user_id editable alternatable],
    required_counts: [],
    approver_attachment_uses: [],
    circulations: %i[_id level user_type user_id],
    circulation_attachment_uses: []
  ].freeze

  attr_accessor :cur_site, :cur_group, :cur_user, :item, :route_params

  class << self
    def normalize_route_attributes(params)
      params = params.to_h if params.respond_to?(:to_h)
      params = params.with_indifferent_access

      {
        approvers: normalize_route_hashes(params[:approvers]),
        required_counts: normalize_route_array(params[:required_counts]),
        approver_attachment_uses: normalize_route_array(params[:approver_attachment_uses]),
        circulations: normalize_route_hashes(params[:circulations]),
        circulation_attachment_uses: normalize_route_array(params[:circulation_attachment_uses])
      }
    end

    def normalize_route_hashes(values)
      Array(values).filter_map do |value|
        next if value.blank?

        value = value.to_h if value.respond_to?(:to_h)
        next unless value.is_a?(Hash)

        value
      end
    end

    def normalize_route_array(values)
      Array(values)
    end
  end

  attribute :approvers
  attribute :required_counts
  attribute :approver_attachment_uses
  attribute :circulations
  attribute :circulation_attachment_uses

  validate :validate_item_state
  validate :validate_completed_levels
  validate :validate_route
  validate :validate_resolved_route

  def call
    return false if invalid?

    apply_workflow_states
    item.workflow_current_circulation_level = 0
    item.workflow_state = Gws::Workflow2::File::WORKFLOW_STATE_REQUEST if item.workflow_state.present?
    item.save
  end

  def route
    @route ||= begin
      route_attributes = self.class.normalize_route_attributes(
        approvers: approvers,
        required_counts: required_counts,
        approver_attachment_uses: approver_attachment_uses,
        circulations: circulations,
        circulation_attachment_uses: circulation_attachment_uses
      )
      route = Gws::Workflow2::Route.new(
        cur_site: cur_site,
        cur_user: cur_user,
        site: cur_site,
        name: item.name.presence || Gws::Workflow2::Route.model_name.human,
        pull_up: item.workflow_pull_up.presence || 'disabled',
        on_remand: item.workflow_on_remand.presence || 'back_to_init',
        approvers: route_attributes[:approvers],
        required_counts: route_attributes[:required_counts],
        approver_attachment_uses: route_attributes[:approver_attachment_uses],
        circulations: route_attributes[:circulations],
        circulation_attachment_uses: route_attributes[:circulation_attachment_uses]
      )
      route.valid?
      route
    end
  end

  private

  def validate_item_state
    if item.deleted?
      errors.add :base, :auth_error
      return
    end

    if %w(approve approve_without_approval).include?(item.workflow_state)
      errors.add :base, I18n.t('gws/workflow2.errors.messages.reroute_route_approved')
    end
  end

  def validate_completed_levels
    return if item.workflow_approvers.blank?

    item.workflow_levels.each do |level|
      next unless item.send(:workflow_completed_at?, level)

      errors.add :base, I18n.t('gws/workflow2.errors.messages.reroute_route_completed_level')
      return
    end
  end

  def validate_route
    return if route.errors.blank?

    route.errors.full_messages.each { |message| errors.add :base, message }
  end

  def validate_resolved_route
    return if route.errors.present?

    resolve_route
    item.workflow_approvers.each do |approver|
      errors.add :base, approver[:error] if approver[:error].present?
    end
    item.workflow_circulations.each do |circulation|
      errors.add :base, circulation[:error] if circulation[:error].present?
    end

    if item.workflow_approvers.blank?
      errors.add :workflow_approvers, :not_select
    end

    item.send(:validate_workflow_required_counts)
    item.errors.full_messages.each { |message| errors.add :base, message }
    item.errors.clear
  end

  def resolve_route
    return if @resolved

    resolver = Gws::Workflow2::ApproverResolver.new(
      cur_site: cur_site, cur_group: cur_group, cur_user: cur_user, route: route, item: item)
    resolver.resolve
    @resolved = true
  end

  def apply_workflow_states
    resolve_route

    current_level = item.workflow_levels.first
    item.workflow_approvers = item.workflow_approvers.map do |approver|
      approver = approver.slice(:level, :user_type, :user_id, :editable, :alternate_to)
      approver[:state] = approver[:level] == current_level ? 'request' : 'pending'
      approver[:comment] = ''
      approver
    end
    item.workflow_circulations = item.workflow_circulations.map do |circulation|
      circulation = circulation.slice(:level, :user_type, :user_id)
      circulation[:state] = 'pending'
      circulation
    end
  end
end
