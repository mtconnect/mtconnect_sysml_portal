require 'json'

# Distills the SysML model into a neutral JSON for the Python mapper and OWL generator (iofmap): packages,
# classes, enumerations and data types, with their generalizations, attributes and associations. No OWL or
# IOF decisions are made here; the pattern generators in iofmap make them.
#
# {
#   "version": "2.8",
#   "packages": [{"id", "name", "parent", "root", "path": [names, outermost first], "types": n}],
#   "types": [{"id", "name", "type": "uml:Class" | "uml:AssociationClass" | "uml:Enumeration" | ...,
#              "package", "abstract", "definition", "parents": [ids], "introduced", "deprecated" (versions),
#              "relations": [{"name", "kind": "attribute" | "association", "owner", "target", "target_name",
#                             "target_type", "default", "association_participant", "documentation"}],
#              "literals": [{"name", "definition"}]}]
# }
module ModelExport
  TYPES = %w[uml:Class uml:AssociationClass uml:Enumeration uml:DataType uml:PrimitiveType].freeze

  def self.resolve(ptr)
    LazyPointer === ptr ? (ptr.resolve && ptr.obj) : ptr
  end

  def self.package_path(model)
    path = []
    m = model
    while m
      path.unshift(m.name)
      m = m.parent
    end
    path
  end

  # The MTConnect version an element was introduced or deprecated in (nil when not)
  def self.version_of(element, which)
    element.respond_to?(which) ? element.send(which)&.to_s : nil
  rescue StandardError
    nil
  end

  def self.relation_record(type, rel)
    end_ = rel.is_a?(Relation::Association) ? rel.final_target : rel.target
    target = resolve(end_&.type)
    default = rel.default
    default = resolve(default)&.name if LazyPointer === default
    {
      'name' => rel.name,
      'kind' => rel.is_a?(Relation::Association) ? 'association' : 'attribute',
      'owner' => rel.owner.respond_to?(:id) ? rel.owner.id : nil,
      'target' => Type === target ? target.id : nil,
      'target_name' => target.respond_to?(:name) ? target.name : nil,
      'target_type' => Type === target ? target.type : nil,
      'default' => default.nil? ? nil : default.to_s,
      'association_participant' => type.send(:association_participant?, rel) ? true : false,
      'documentation' => rel.documentation.to_s,
      'deprecated' => version_of(rel, :deprecated)
    }
  end

  def self.type_record(type)
    relations = type.relations.select do |rel|
      rel.target && (rel.is_a?(Relation::Attribute) || rel.is_a?(Relation::Association))
    end
    record = {
      'id' => type.id, 'name' => type.name, 'type' => type.type, 'package' => type.model.name,
      'abstract' => type.abstract? ? true : false,
      'definition' => type.send(:plain_documentation) || '',
      'parents' => type.owl_parents.map(&:id),
      'introduced' => version_of(type, :introduced), 'deprecated' => version_of(type, :deprecated),
      'relations' => relations.map { |rel| relation_record(type, rel) }
    }
    if type.type == 'uml:Enumeration'
      record['literals'] = type.literals.map do |lit|
        { 'name' => lit.name, 'definition' => type.send(:literal_definition, lit) || '',
          'deprecated' => version_of(lit, :deprecated) }
      end
    end
    record
  end

  def self.export(path)
    packages = OwlModel.models.each_value.reject { |m| m.name.nil? }.map do |m|
      { 'id' => m.xmi['xmi:id'], 'name' => m.name, 'parent' => m.parent&.name, 'root' => m.root.name,
        'path' => package_path(m), 'types' => m.types.size }
    end
    types = OwlModel.models.each_value.flat_map(&:types).select do |t|
      TYPES.include?(t.type) && t.name && !t.name.empty?
    end
    data = { 'version' => $mtconnect_version, 'packages' => packages,
             'types' => types.map { |t| type_record(t) } }
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate(data))
    $logger.info "Exported #{types.size} types in #{packages.size} packages to #{path}"
  end
end
