require 'type'
require 'sysml2/helpers'

# A UML classifier written as a SysML v2 definition:
#   Class, AssociationClass             part def (attribute def for <<valueType>> classes)
#   DataType, PrimitiveType             attribute def, specializing ScalarValues for the MTConnect primitives
#   Enumeration                         enum def (abstract attribute def when it has no literals of its own)
#   Stereotype                          metadata def
#   InstanceSpecification               written by SysML2Instances
class SysML2Type < Type
  include SysML2Helpers

  # A UML property owned by a classifier
  class Feature
    include SysML2Helpers

    attr_reader :id, :name, :owner, :xmi

    @@features = {}

    def self.clear
      @@features.clear
    end

    def self.for_id(id)
      @@features[id]
    end

    def initialize(owner, xmi)
      @owner, @xmi = owner, xmi
      @id = xmi['xmi:id']
      @name = xmi['name']
      @@features[@id] = self
    end

    attr_reader :model_issue

    def rename(name)
      @name = name
    end

    # Features redefined by features whose types do not conform to theirs are widened: they lose their type, so
    # that every redefinition conforms (Observation::result : string is redefined by numbers, enumerations and
    # data sets)
    def widen(redefining, to_type)
      (@widened_by ||= []) << redefining
      @widened_type = to_type
    end

    def widened?
      !@widened_by.nil?
    end

    # The type after widening: the original type until widened, then the common supertype (nil when untyped)
    def effective_type
      widened? ? @widened_type : type
    end

    # A redefinition whose type conflicts with an enumeration: an error in the model that is reported, not repaired
    def model_issue!(message)
      @model_issue = message
    end

    def type
      @type = SysML2Type.type_for_id(@xmi['type']) unless defined? @type
      @type
    end

    # A UML primitive given by href instead of a type id
    def primitive_type
      href = @xmi.at('./type')&.[]('href')
      UML_PRIMITIVES[href.split('#').last.sub(/\ASysML_dataType\./, '')] if href
    end

    def type_ref
      return @widened_type&.qname if widened?
      return nil if @model_issue

      if type&.generated?
        type.qname
      else
        primitive_type
      end
    end

    def composite?
      @xmi['aggregation'] == 'composite'
    end

    def association?
      !@xmi['association'].nil?
    end

    def read_only?
      @xmi['isReadOnly'] == 'true'
    end

    def documentation
      @documentation ||= Documentation.new(@xmi)
    end

    def stereotypes
      Stereotype.stereotype(@id)
    end

    # part, ref part, attribute or ref
    def keyword
      if widened? and @widened_type
        @widened_type.attribute_like? ? 'attribute' : (composite? ? 'part' : 'ref part')
      elsif widened?
        kinds = [self, *@widened_by].map { |f| f.type.nil? || f.type.attribute_like? || !f.type.generated? }
        kinds.all? ? 'attribute' : 'ref'
      elsif type&.generated?
        type.attribute_like? ? 'attribute' : (composite? ? 'part' : 'ref part')
      elsif primitive_type
        'attribute'
      elsif (r = redefinitions.first)
        r.keyword
      else
        association? ? 'ref' : 'attribute'
      end
    end

    def explicit_redefinitions
      @xmi.xpath('./redefinedProperty').map { |r| Feature.for_id(r['xmi:idref']) }.compact
    end

    # The features of generated supertypes this feature redefines. A feature that has the name of an inherited
    # feature redefines it, since SysML v2 does not allow a feature to hide an inherited one.
    def redefinitions
      @redefinitions ||= begin
        ancestors = @owner.ancestors
        inherited = @owner.inherited_feature(@name)
        # A redefinition of a feature further up redefines the nearest feature with that name, which in turn
        # redefines it; otherwise both would be inherited
        redefs = explicit_redefinitions.select { |f| ancestors.include?(f.owner) }
                                       .map { |f| f.name == @name && inherited ? inherited : f }.uniq
        if inherited and redefs.any? { |f| f.name != @name }
          # The XMI redefines a feature with another name (units redefining Observation::type) while a feature
          # with this name is inherited: redefine the inherited one
          SysML2Type.repair(:redefinition, "#{@owner.name}::#{@name} redefined #{redefs.map { |r| "#{r.owner.name}::#{r.name}" }.join(', ')}")
          redefs = [inherited]
        elsif redefs.empty? and inherited
          redefs = [inherited]
        end
        redefs
      end
    end

    def subsettings
      ancestors = @owner.ancestors
      redefined = explicit_redefinitions.map(&:id)
      @xmi.xpath('./subsettedProperty').map { |r| Feature.for_id(r['xmi:idref']) }.compact
          .reject { |f| redefined.include?(f.id) or !ancestors.include?(f.owner) }
    end

    # The qualified name of this feature, for redefinitions and subsettings
    def qref
      "#{@owner.qname}::#{declared_name(@name)}"
    end

    def opposite
      return nil unless (aid = @xmi['association'])

      assoc = @xmi.document.at("//packagedElement[@xmi:id='#{aid}']")
      return nil unless assoc

      other = assoc.xpath('./memberEnd').map { |m| m['xmi:idref'] }.find { |i| i != @id }
      Feature.for_id(other)
    end
  end

  attr_reader :features

  def initialize(model, e)
    super
    @features = @xmi.xpath('./ownedAttribute[@xmi:type="uml:Property"]').select { |a| a['name'] and !a['name'].empty? }
                    .map { |a| Feature.new(self, a) }
    rename_duplicate_features
  end

  # A classifier cannot have two features with the same name. The later ones get their type's name appended
  # (Configuration::isConfigurationFor : Composition becomes isConfigurationForComposition).
  def rename_duplicate_features
    seen = Set.new
    @features.each do |f|
      next if seen.add?(f.name)

      type_name = SysML2Type.type_for_id(f.xmi['type'])&.name || LazyPointer.new(f.xmi['type']).obj&.name
      new_name = "#{f.name}#{type_name.to_s.gsub(/[^A-Za-z0-9]/, '')}"
      SysML2Type.repair(:duplicate, "#{@name}::#{f.name} renamed to #{new_name}")
      f.rename(new_name)
      seen.add(new_name)
    end
  end

  def self.clear
    super
    Feature.clear
  end

  def self.types
    @@types_by_id.values.select { |t| SysML2Type === t }
  end

  # Checks the types of all redefinitions before anything is written
  def self.prepare
    types.select(&:generated?).each do |t|
      t.features.each do |f|
        f.redefinitions.each do |r|
          base = r.effective_type
          # Already untyped: every redefinition conforms, but its kind decides whether r is an attribute or a ref
          if r.widened? and base.nil?
            r.widen(f, nil)
            next
          end
          next unless f.type&.generated? and base&.generated? and !f.type.conforms_to?(base)

          common = [base, *base.ancestors].find { |a| f.type.conforms_to?(a) }
          if r.type.enumeration? and common.nil?
            msg = "#{t.name}::#{f.name} : #{f.type.name} redefines #{r.owner.name}::#{r.name} : #{r.type.name}"
            f.model_issue!(msg)
            repair(:model_issue, msg)
          else
            r.widen(f, common)
            repair(:widened, "#{r.owner.name}::#{r.name} : #{r.type.name} -> #{common ? common.name : '(untyped)'}|#{t.name}")
          end
        end
      end
    end
  end

  def kind
    @kind ||= case @type
              when 'uml:Class', 'uml:AssociationClass'
                # A value type that specializes a part definition (AlarmLimitResult :> DataSet) is a part definition
                stereotype?('valueType') && generals.none? { |g| g.kind == :part_def } ? :attribute_def : :part_def
              when 'uml:DataType', 'uml:PrimitiveType'
                :attribute_def
              when 'uml:Enumeration'
                own_literals.empty? && enum_specializations? ? :enum_root : :enum_def
              when 'uml:Stereotype'
                :metadata_def
              when 'uml:InstanceSpecification'
                :instance
              end
  end

  def generated?
    !kind.nil? and kind != :instance and @model.generated?
  end

  def attribute_like?
    %i[attribute_def enum_def enum_root].include?(kind)
  end

  def enumeration?
    %i[enum_def enum_root].include?(kind)
  end

  def stereotype?(name)
    @stereotypes&.any? { |s| s.name == name }
  end

  def ref_name
    identifier_for(@name)
  end

  def qname
    "#{@model.qname}::#{ref_name}"
  end

  def generals
    @generals ||= @xmi.xpath('./generalization').map { |g| SysML2Type.type_for_id(g['general']) }.compact
  end

  # Supertypes written as specializations. Glossary terms are not generated, and an enumeration cannot specialize
  # an enumeration with literals in SysML v2, so their literals are copied (see #literals) and the specialization
  # goes to the nearest supertype without literals.
  def supertypes
    @supertypes ||= begin
      sups = generals.select(&:generated?)
      if enumeration?
        sups = sups.flat_map { |g| g.kind == :enum_def ? g.supertypes : [g] }.uniq
      end
      sups
    end
  end

  def ancestors
    @ancestors ||= supertypes.flat_map { |s| [s, *s.ancestors] }.uniq
  end

  def conforms_to?(type)
    equal?(type) or ancestors.include?(type)
  end

  def inherited_feature(name)
    ancestors.each do |a|
      f = a.features.find { |x| x.name == name }
      return f if f
    end
    nil
  end

  def all_features
    seen = Set.new
    [self, *ancestors].flat_map(&:features).select { |f| seen.add?(f.name) }
  end

  def feature(name)
    all_features.find { |f| f.name == name }
  end

  def enum_specializations?
    SysML2Type.types.any? { |t| t.generals.include?(self) and t.type == 'uml:Enumeration' }
  end

  # [name, Literal] for the literals in the XMI. The framework escapes `^` for markdown, so names are read here.
  def own_literals
    @own_literals ||= @xmi.xpath('./ownedLiteral').map do |l|
      [l['name'].split('=').first, Type::Literal.literal_for_id(l['xmi:id'])]
    end
  end

  # Own literals followed by the literals inherited from enumerations with literals
  def literals_with_origin
    @literals_with_origin ||= begin
      seen = Set.new
      own = own_literals.map { |n, l| [n, l, self] }
      inherited = generals.select { |g| g.kind == :enum_def }.flat_map(&:literals_with_origin)
      (own + inherited).select { |n, _, _| seen.add?(n) }
    end
  end

  def literal_named?(name)
    literals_with_origin.any? { |n, _, _| n == name }
  end

  def literal_ref(name)
    "#{qname}::#{declared_name(name)}"
  end

  # :boolean, :integer, :real or :string for types derived from the MTConnect primitives
  def scalar_kind
    return @scalar_kind if defined? @scalar_kind

    @scalar_kind = case PRIMITIVE_BASES[@name]
                   when 'ScalarValues::Boolean' then :boolean
                   when 'ScalarValues::Integer' then :integer
                   when 'ScalarValues::Real' then :real
                   when 'ScalarValues::String' then :string
                   else generals.lazy.map(&:scalar_kind).find(&:itself)
                   end
  end

  def metadata_annotations(w, stereotypes)
    SysML2Type.metadata_annotations(w, stereotypes)
  end

  # Writes the MTConnect profile stereotypes applied to an element as metadata usages
  def self.metadata_annotations(w, stereotypes)
    (stereotypes || []).each do |st|
      md = SysML2Type.metadata_def(st.name)
      next unless md

      values = md.features.reject { |f| f.name.start_with?('base_') }.filter_map do |f|
        v = st.tags[f.name]
        next if v.nil? or (v.respond_to?(:empty?) and v.empty?)

        "#{f.declared_name(f.name)} = #{f.type&.scalar_kind == :integer ? v : string_literal(v)};"
      end
      if values.empty?
        w.line "@#{md.qname};"
      else
        w.line "@#{md.qname} { #{values.join(' ')} }"
      end
    end
  end

  def self.metadata_def(stereotype_name)
    @@metadata_defs ||= types.select { |t| t.kind == :metadata_def and t.generated? }
                             .to_h { |t| [t.name.gsub(/[^A-Za-z0-9]/, ''), t] }
    @@metadata_defs[stereotype_name.gsub(/[^A-Za-z0-9]/, '')]
  end

  def self.reset
    @@metadata_defs = nil
    @@repairs = Hash.new { |h, k| h[k] = [] }
  end

  # Records a repair of the XMI that SysML v2 requires; reported at the end of the generation
  def self.repair(kind, detail)
    @@repairs[kind] << detail unless @@repairs[kind].include?(detail)
  end

  def self.repairs
    @@repairs
  end

  def specialization_text
    sups = supertypes.map(&:qname)
    sups = [PRIMITIVE_BASES[@name]] if sups.empty? and PRIMITIVE_BASES[@name]
    sups.empty? ? '' : " :> #{sups.join(', ')}"
  end

  def write(w)
    case kind
    when :part_def then write_definition(w, 'part def')
    when :attribute_def then write_definition(w, 'attribute def')
    when :enum_root then write_definition(w, 'abstract attribute def', abstract: false)
    when :enum_def then write_enum(w)
    when :metadata_def then write_metadata_def(w)
    end
  end

  def write_definition(w, keyword, abstract: abstract?)
    head = "#{abstract ? 'abstract ' : ''}#{keyword} #{identification(@name)}#{specialization_text}"
    w.optional_block(head) do
      write_body_header(w)
      @features.each { |f| write_feature(w, f) }
      write_constraints(w)
    end
  end

  def write_body_header(w)
    metadata_annotations(w, @stereotypes)
    write_documentation(w, @documentation)
  end

  def write_enum(w)
    w.optional_block("enum def #{identification(@name)}#{specialization_text}") do
      write_body_header(w)
      origin = self
      literals_with_origin.each do |name, lit, from|
        unless from.equal?(origin)
          w.line "// literals of #{from.qname}"
          origin = from
        end
        w.optional_block("enum #{identification(name)}") do
          metadata_annotations(w, lit&.stereotypes)
          write_documentation(w, lit&.description)
        end
      end
    end
  end

  def write_metadata_def(w)
    w.optional_block("metadata def #{identification(@name)}") do
      write_documentation(w, @documentation)
      @features.reject { |f| f.name.start_with?('base_') }.each do |f|
        type = f.type&.generated? ? f.type.qname : f.primitive_type
        type = nil if type and !(f.type.nil? or f.type.attribute_like?)
        w.line "attribute #{declared_name(f.name)}#{type ? " : #{type}" : ''} [0..1];"
      end
    end
  end

  def write_constraints(w)
    @xmi.xpath('./ownedRule').each do |rule|
      spec = rule.at('./specification')
      body = spec&.at('./body')&.text
      next unless body

      lang = spec.at('./language')&.text
      write_comment(w, 'comment', lang ? "#{lang}: #{body}" : body, rule['name'])
    end
  end

  def write_feature(w, f)
    redefs = f.redefinitions
    same_name = redefs.length == 1 && redefs.first.name == f.name
    decl = +if same_name
             ":>> #{declared_name(f.name)}"
           elsif redefs.empty?
             declared_name(f.name)
           else
             "#{declared_name(f.name)} :>> #{redefs.map(&:qref).join(', ')}"
           end

    type = f.type_ref
    decl << " : #{type}" if type
    mult = multiplicity(f.xmi)
    mult ||= '[1]' if redefs.empty?
    decl << " #{mult}" if mult
    subs = f.subsettings
    decl << " :> #{subs.map(&:qref).join(', ')}" unless subs.empty?

    value = default_value(f)
    if f.model_issue
      w.line "// MTConnect model issue: #{f.model_issue}#{value ? "; value #{value} not bound" : ''}"
      value = nil
    end
    if value
      decl << (f.read_only? ? " = #{value}" : " default #{value}")
    end

    w.optional_block("#{f.keyword} #{decl}") do
      metadata_annotations(w, f.stereotypes)
      write_documentation(w, f.documentation)
    end
  end

  # The value a feature is bound to (read-only with a default) in this classifier or its supertypes
  def bound_value(name)
    f = feature(name)
    f&.read_only? ? default_value(f) : nil
  end

  def default_value(f)
    v = f.xmi.at('./defaultValue')
    return nil unless v

    SysML2Type.value_expression(v, f.type)
  end

  # A SysML v2 expression for a UML value specification, or nil. Instance values that are instances (not literals)
  # are left to the instance writer.
  def self.value_expression(v, type)
    case v['xmi:type']
    when 'uml:InstanceValue'
      literal_expression(v['instance'], type)
    when 'uml:LiteralString'
      literal_value(v['value'] || '', type)
    when 'uml:LiteralInteger', 'uml:LiteralUnlimitedNatural'
      literal_value(v['value'] || '0', type)
    when 'uml:LiteralReal'
      literal_value(v['value'] || '0.0', type)
    when 'uml:LiteralBoolean'
      v['value'] == 'true' ? 'true' : 'false'
    when 'uml:OpaqueExpression'
      body = v.at('./body')&.text
      if body.nil? or body == 'null'
        nil
      elsif type&.enumeration? and type.literal_named?(body)
        type.literal_ref(body)
      elsif type.nil? or type.scalar_kind == :string
        string_literal(body)
      end
    end
  end

  def self.string_literal(s)
    '"' + s.to_s.gsub('\\', '\\\\\\\\').gsub('"', '\\"').gsub("\n", '\\n') + '"'
  end

  # A literal coerced to the scalar kind of the feature's type
  def self.literal_value(s, type)
    if type&.enumeration?
      return type.literal_ref(s) if type.literal_named?(s)

      repair(:value, "\"#{s}\" is not a literal of #{type.name}")
    end
    case type&.scalar_kind
    when :integer
      return s.to_f.to_i.to_s if s.match?(/\A-?\d+(\.0*)?\z/)
    when :real
      return s.include?('.') || s.match?(/[eE]/) ? s : "#{s}.0" if s.match?(/\A-?\d+(\.\d*)?([eE][-+]?\d+)?\z/)
    when :boolean
      return s.downcase if %w[true false].include?(s.downcase)
    when nil
      return s if s.match?(/\A-?\d+(\.\d+)?\z/) and type.nil?
    end
    string_literal(s)
  end

  # A reference to an enumeration literal, as a literal of the feature's type when the literal was copied into it
  def self.literal_expression(id, type)
    lit = Type::Literal.literal_for_id(id)
    return nil unless lit

    xmi_name = lit.name.gsub('\^', '^')
    if type and !type.enumeration? and type.scalar_kind == :string
      string_literal(xmi_name)
    elsif type&.enumeration? and type.literal_named?(xmi_name)
      type.literal_ref(xmi_name)
    elsif lit.owner.respond_to?(:literal_ref) and lit.owner.generated?
      lit.owner.literal_ref(xmi_name)
    end
  end
end
