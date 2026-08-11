class Gws::Workflow2::Frames::ApproversController < ApplicationController
  include Gws::ApiFilter

  before_action :set_frame_id

  helper_method :ref, :route_options, :use_agent?, :route_id, :route, :find_approver, :find_circulator, :routing_error?
  helper_method :with_approval?
  helper_method :reroute_route_allowed?, :route_edit_item, :route_editor_available?

  layout "ss/item_frame"

  model Gws::Workflow2::File

  private

  def set_frame_id
    @frame_id = "workflow-approver-frame"
  end

  def ref
    @ref ||= begin
      ref = params[:ref].to_s.presence
      if ref && !Sys::TrustedUrlValidator.valid_url?(ref)
        ref = nil
      end

      ref.presence || gws_workflow2_file_path(state: 'all', id: @item)
    end
  end

  def route_options
    @route_options ||= Gws::Workflow2::Route.route_options(@cur_user, cur_site: @cur_site, item: @item)
  end

  def use_agent?
    @item.agent_enabled?
  end

  def default_route_id
    return "restart" if @item.workflow_state == "cancelled"
    @item.form.try(:default_route_id).presence
  end

  def route_id
    return @route_id if @route_id

    if params.key?(:item)
      route_id = params.require(:item).permit(:route_id)[:route_id]
    end
    route_id = default_route_id if route_id.blank?
    route_id = "my_group" if route_id.blank?

    if BSON::ObjectId.legal?(route_id)
      # 申請フォームにセットされている既定の route が削除されているかもしれない
      # route が削除されている場合、@route_id に "my_group" をセットする
      @route = Gws::Workflow2::Route.site(@cur_site).find(route_id) rescue nil
      @route_id = @route ? route_id : "my_group"
    else
      @route_id = route_id
      @route = nil
    end

    @route_id
  end

  def route
    return @route if instance_variable_defined?(:@route)

    route_id
    @route
  end

  def show_template
    if @item.try(:cloned_name?) && @item.readable?(@cur_user, site: @cur_site)
      "cloned_name"
    elsif @item.not_yet_requested? && @item.owned?(@cur_user)
      "edit"
    elsif @item.readable?(@cur_user, site: @cur_site)
      "show"
    end
  end

  def find_approver(user_id)
    @id_approver_map ||= begin
      # rubocop:disable Rails/Pluck
      user_ids = @item.workflow_approvers.map { |approver| approver[:user_id] }
      user_ids += @item.workflow_circulations.map { |circulation| circulation[:user_id] }
      # rubocop:enable Rails/Pluck
      user_ids.uniq!
      user_ids.compact!

      Gws::User.all.site(@cur_site).active.only(:id, :name, :uid, :email).in(id: user_ids).to_a.index_by(&:id)
    end

    @id_approver_map[user_id]
  end
  alias find_circulator find_approver

  def interpret_route
    route_source = submitted_route_edit_item || route || route_id.to_sym
    resolver = Gws::Workflow2::ApproverResolver.new(
      cur_site: @cur_site, cur_user: @cur_user, cur_group: @cur_group, route: route_source, item: @item)
    if params.key?(:item)
      resolver.attributes = params.require(:item).permit(*Gws::Workflow2::ApproverResolver::PERMIT_PARAMS)
    end
    resolver.resolve
  end

  def routing_error?
    return true if @item.workflow_approvers.any? { |approver| approver[:error].present? }
    return true if @item.workflow_circulations.any? { |circulation| circulation[:error].present? }
    false
  end

  def with_approval?
    @item.form.try(:approval_state_with_approval?)
  end

  def reroute_route_allowed?
    return false if @item.deleted?
    return false if %w(approve approve_without_approval).include?(@item.workflow_state)
    return false if route_completed_level?

    @item.allowed?(:reroute, @cur_user, site: @cur_site, adds_error: false)
  end

  def route_completed_level?
    @item.workflow_levels.any? { |level| @item.send(:workflow_completed_at?, level) }
  end

  def route_edit_item
    @route_edit_item ||= begin
      route_item = Gws::Workflow2::Route.new(
        cur_site: @cur_site,
        cur_user: @cur_user,
        site: @cur_site,
        name: @item.name.presence || Gws::Workflow2::Route.model_name.human,
        pull_up: @item.workflow_pull_up.presence || 'disabled',
        on_remand: @item.workflow_on_remand.presence || 'back_to_init',
        approvers: route_edit_approvers,
        required_counts: @item.workflow_required_counts,
        approver_attachment_uses: @item.workflow_approver_attachment_uses,
        circulations: route_edit_circulations,
        circulation_attachment_uses: @item.workflow_circulation_attachment_uses
      )
      route_item.valid?
      route_item
    end
  end

  def route_editor_available?
    return false if @item.workflow_approvers.any? { |approver| approver[:user_type] == "special" }
    return false if @item.workflow_circulations.any? { |circulation| circulation[:user_type] == "special" }

    true
  end

  def submitted_route_edit_item
    return unless params.key?(:item)
    return if params.key?(:route) || params.key?(:reload)

    item_params = params.require(:item)
    return unless item_params.key?("approvers") || item_params.key?("required_counts") || item_params.key?("circulations")

    @route_edit_item ||= begin
      permitted = item_params.permit(
        :workflow_pull_up, :workflow_on_remand, *Gws::Workflow2::RerouteRouteService::PERMIT_PARAMS)
      route_attributes = Gws::Workflow2::RerouteRouteService.normalize_route_attributes(permitted)
      base_route = route
      route_item = Gws::Workflow2::Route.new(
        cur_site: @cur_site,
        cur_user: @cur_user,
        site: @cur_site,
        name: @item.name.presence || Gws::Workflow2::Route.model_name.human,
        pull_up: permitted[:workflow_pull_up].presence || base_route.try(:pull_up).presence || 'disabled',
        on_remand: permitted[:workflow_on_remand].presence || base_route.try(:on_remand).presence || 'back_to_init',
        approvers: route_attributes[:approvers],
        required_counts: route_attributes[:required_counts],
        approver_attachment_uses: route_attributes[:approver_attachment_uses],
        circulations: route_attributes[:circulations],
        circulation_attachment_uses: route_attributes[:circulation_attachment_uses]
      )
      route_item.valid?
      @route = route_item
      route_item
    end
  end

  def route_edit_approvers
    @item.workflow_approvers.to_a.map do |approver|
      {
        _id: BSON::ObjectId.new.to_s, level: approver[:level], user_type: Gws::User.name,
        user_id: approver[:user_id], editable: approver[:editable], alternatable: approver[:alternatable]
      }
    end
  end

  def route_edit_circulations
    @item.workflow_circulations.to_a.map do |circulation|
      {
        _id: BSON::ObjectId.new.to_s, level: circulation[:level], user_type: Gws::User.name,
        user_id: circulation[:user_id]
      }
    end
  end

  public

  def show
    template = show_template
    if template
      interpret_route if template == "edit" && with_approval?
      render template: template
      return
    end

    render plain: t("errors.messages.auth_error"), status: :forbidden
  end

  def update
    unless @item.allowed?(:edit, @cur_user, site: @cur_site, adds_error: false)
      @item.errors.add :base, :auth_error
      render template: "edit", status: :forbidden
      return
    end

    interpret_route if with_approval?

    if params.key?(:route)
      render template: "edit", status: :ok
      return
    end
    if params.key?(:reload)
      @item.attributes = params.require(:item).permit(*%i[workflow_agent_type workflow_user_id workflow_comment])
      render template: "edit", status: :ok
      return
    end

    if with_approval?
      service_class = Gws::Workflow2::RequestService
    else
      service_class = Gws::Workflow2::RequestWithoutApprovalService
    end
    service = service_class.new(
      cur_site: @cur_site, cur_group: @cur_group, cur_user: @cur_user, route_id: route_id, route: route,
      item: @item, ref: ref)
    if params.key?(:item)
      service.attributes = params.require(:item).permit(*service_class::PERMIT_PARAMS)
    end
    unless service.call
      @item.workflow_state = nil
      render template: "edit", status: :unprocessable_content
      return
    end

    flash[:notice] = t("gws/workflow2.notice.requested")
    json = { status: 302, location: ref }
    render json: json, status: :ok, content_type: json_content_type
  end

  def cancel
    set_item

    if @item.workflow_user_id != @cur_user.id && @item.workflow_agent_id != @cur_user.id
      @item.errors.add :base, :auth_error
      render template: "show", status: :forbidden
      return
    end

    service = Gws::Workflow2::CancelService.new(
      cur_site: @cur_site, cur_group: @cur_group, cur_user: @cur_user, item: @item, ref: ref)
    unless service.call
      render template: "show", status: :unprocessable_content
      return
    end

    flash[:notice] = t("workflow.notice.request_cancelled")
    json = { status: 302, location: ref }
    render json: json, status: :ok, content_type: json_content_type
  end

  def reroute
    set_item
    unless @item.allowed?(:reroute, @cur_user, site: @cur_site, adds_error: false)
      @item.errors.add :base, :auth_error
      render template: "edit", status: :forbidden
      return
    end

    service = Gws::Workflow2::RerouteService.new(
      cur_site: @cur_site, cur_group: @cur_group, cur_user: @cur_user, item: @item, ref: ref)
    service.attributes = params.require(:item).permit(*Gws::Workflow2::RerouteService::PERMIT_PARAMS)
    unless service.call
      render template: "edit", status: :unprocessable_content
      return
    end

    flash[:notice] = t("gws/workflow2.notice.rerouted")
    json = { status: 302, location: ref }
    render json: json, status: :ok, content_type: json_content_type
  end

  def edit_route
    set_item
    unless reroute_route_allowed?
      @item.errors.add :base, :auth_error
      render template: "show", status: :forbidden
      return
    end

    render template: "edit_route"
  end

  def update_route
    set_item
    unless reroute_route_allowed?
      @item.errors.add :base, :auth_error
      render template: "edit_route", status: :forbidden
      return
    end

    service = Gws::Workflow2::RerouteRouteService.new(
      cur_site: @cur_site, cur_group: @cur_group, cur_user: @cur_user, item: @item)
    service.attributes = params.require(:item).permit(*Gws::Workflow2::RerouteRouteService::PERMIT_PARAMS)
    unless service.call
      service.errors.full_messages.each { |message| @item.errors.add :base, message }
      @route_edit_item = service.route
      render template: "edit_route", status: :unprocessable_content
      return
    end

    flash[:notice] = t("gws/workflow2.notice.rerouted_route")
    json = { status: 302, location: ref }
    render json: json, status: :ok, content_type: json_content_type
  end
end
