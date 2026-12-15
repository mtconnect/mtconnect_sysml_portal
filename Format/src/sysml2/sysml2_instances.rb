require 'sysml2/helpers'

# Writes the instance specifications of a package as a SysML v2 instance model.
#
# Each instance becomes a part usage typed by its classifier. Composition (a slot of a composite feature, or a slot
# of the opposite end of one) nests the part in its owner and makes it subset the composite feature, so
#   mtcd_d1.hasComponent = mtcd_cont   and   mtcd_cont.isComponentOf = mtcd_d1
# both become
#   part mtcd_d1 : Device { part mtcd_cont : Controller :> hasComponent { ... } }
# Values of attributes are bound with `:>> feature = value`, and every other reference to an instance is bound to
# the path of the referenced part (mtcd.mtcd_d1.mtcd_cont). Unnamed instance specifications classified by
# associations are links; they are folded into the references of the instances they connect.
class SysML2Instances
  include SysML2Helpers

  Instance = Struct.new(:type, :xmi, :name, :classifier, :container, :container_feature, :children, :values, :refs) do
    def id
      xmi['xmi:id']
    end
  end

  Edge = Struct.new(:owner, :feature, :target)

  attr_reader :warnings

  def initialize(model, types)
    @model = model
    @instances = {}
    @warnings = []
    links = []
    types.each do |t|
      if t.name.nil? or t.name.empty?
        links << t
      else
        classifier = t.xmi.xpath('./classifier').map { |c| SysML2Type.type_for_id(c['xmi:idref']) }
                      .find { |c| c&.generated? }
        @instances[t.id] = Instance.new(t, t.xmi, t.name, classifier, nil, nil, [], [], [])
      end
    end
    @links = links
    collect_edges
    assign_containers
    assign_values
  end

  def self.registry
    @@registry ||= {}
  end

  def self.clear
    @@registry = {}
  end

  def register
    @instances.each_value { |i| SysML2Instances.registry[i.id] = [self, i] }
  end

  def roots
    @instances.values.select { |i| i.container.nil? }
  end

  # owner.feature includes target, from the slots of the named instances and of the links
  def collect_edges
    @edges = []
    @instances.each_value do |inst|
      inst.xmi.xpath('./slot').each do |slot|
        feature = SysML2Type::Feature.for_id(slot['definingFeature'])
        next unless feature

        slot.xpath('./value[@xmi:type="uml:InstanceValue"]').each do |v|
          target = @instances[v['instance']]
          @edges << Edge.new(inst, feature, target) if target
        end
      end
    end

    @links.each do |link|
      slots = link.xmi.xpath('./slot').map do |s|
        [SysML2Type::Feature.for_id(s['definingFeature']),
         s.xpath('./value[@xmi:type="uml:InstanceValue"]').map { |v| @instances[v['instance']] }.compact]
      end
      next unless slots.length == 2

      slots.each_with_index do |(feature, targets), i|
        next unless feature

        owners = slots[1 - i][1]
        owners.product(targets).each { |o, t| @edges << Edge.new(o, feature, t) }
      end
    end
    @edges.uniq! { |e| [e.owner.id, e.feature.id, e.target.id] }
  end

  # The feature of the owner's classifier for a slot: the slot's feature when the classifier has it, otherwise
  # the feature of the classifier with the same name, otherwise (for features of organizers and links that are not
  # features of the instance's classifier) the classifier's feature with the same aggregation that can hold the
  # target.
  def feature_for(owner, feature, target = nil)
    c = owner.classifier
    return feature unless c

    holds = ->(f) { target&.classifier.nil? || f.type.nil? || target.classifier.conforms_to?(f.type) }
    return feature if c.conforms_to?(feature.owner) and holds.(feature)

    named = c.feature(feature.name)
    return named if named and holds.(named)
    return nil unless target&.classifier

    c.all_features.find do |f|
      f.composite? == feature.composite? and f.type and target.classifier.conforms_to?(f.type)
    end
  end

  def contained_in?(inst, ancestor)
    while inst
      return true if inst.equal?(ancestor)

      inst = inst.container
    end
    false
  end

  def assign_containers
    candidates = []
    @edges.each do |e|
      if e.feature.composite?
        candidates << [0, e.target, e.owner, e.feature, e.owner]
      elsif (o = e.feature.opposite) and o.composite?
        candidates << [1, e.owner, e.target, o, e.target]
      end
    end
    candidates.sort_by { |p, child, *| [p, child.xmi.line] }.each do |_, child, owner, feature, _|
      next if child.container or contained_in?(owner, child)

      f = feature_for(owner, feature, child)
      next unless f

      child.container = owner
      child.container_feature = f
      owner.children << child
    end
    @instances.each_value { |i| i.children.sort_by! { |c| c.xmi.line } }
  end

  def assign_values
    @instances.each_value do |inst|
      inst.xmi.xpath('./slot').each do |slot|
        feature = SysML2Type::Feature.for_id(slot['definingFeature'])
        next unless feature

        values = slot.xpath('./value')
        literals = values.reject { |v| v['xmi:type'] == 'uml:InstanceValue' and @instances[v['instance']] }
        next if literals.empty?

        f = feature_for(inst, feature)
        if f.nil?
          @warnings << "#{inst.name}: #{feature.owner.name}::#{feature.name} is not a feature of #{inst.classifier&.name}"
          next
        end
        exprs = literals.map { |v| SysML2Type.value_expression(v, f.type) }.compact
        # A value the classifier already binds (type = AVAILABILITY for Availability) cannot be bound again
        next if exprs.length == 1 and inst.classifier&.bound_value(f.name) == exprs.first

        inst.values << [f, exprs] unless exprs.empty?
      end
    end

    @edges.each do |e|
      next if implied_by_nesting?(e)

      f = feature_for(e.owner, e.feature, e.target)
      if f.nil?
        @warnings << "#{e.owner.name}: #{e.feature.owner.name}::#{e.feature.name} is not a feature of #{e.owner.classifier&.name}"
        next
      end
      ref = e.owner.refs.find { |rf, _| rf.equal?(f) }
      if ref
        ref[1] << e.target unless ref[1].include?(e.target)
      else
        e.owner.refs << [f, [e.target]]
      end
    end
  end

  # A reference between an instance and the instance it is nested in, in either direction
  def implied_by_nesting?(e)
    if e.target.container.equal?(e.owner)
      e.feature.composite? or e.target.container_feature.name == e.feature.name
    elsif e.owner.container.equal?(e.target)
      held_by = e.owner.container_feature
      o = e.feature.opposite
      !o.nil? && (o.composite? || o.name == held_by.name)
    else
      false
    end
  end

  # The path of an instance as a feature chain, qualified by its package when used from another package
  def path(inst, from_model)
    chain = []
    i = inst
    while i
      chain.unshift(declared_name(identifier_for(i.name)))
      i = i.container
    end
    owner_model = SysML2Instances.registry[inst.id]&.first&.model || @model
    head = owner_model.equal?(from_model) ? chain.shift : "#{owner_model.qname}::#{chain.shift}"
    ([head] + chain).join('.')
  end

  attr_reader :model

  def write(w)
    roots.sort_by { |i| i.xmi.line }.each { |i| write_instance(w, i) }
  end

  def write_instance(w, inst)
    head = "part #{identification(inst.name)}"
    head << " : #{inst.classifier.qname}" if inst.classifier
    head << " :> #{declared_name(inst.container_feature.name)}" if inst.container_feature

    w.optional_block(head) do
      write_documentation(w, inst.type.documentation)
      inst.values.each do |f, exprs|
        w.line "#{f.keyword} :>> #{declared_name(f.name)} = #{sequence(exprs)};"
      end
      inst.refs.each do |f, targets|
        keyword = f.keyword == 'part' ? 'ref part' : f.keyword
        w.line "#{keyword} :>> #{declared_name(f.name)} = #{sequence(targets.map { |t| path(t, @model) })};"
      end
      inst.children.each { |c| write_instance(w, c) }
    end
  end

  def sequence(exprs)
    exprs.length == 1 ? exprs.first : "(#{exprs.join(', ')})"
  end
end
