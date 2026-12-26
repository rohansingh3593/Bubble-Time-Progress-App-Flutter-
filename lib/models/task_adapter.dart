part of 'task_model.dart';

class TaskAdapter extends TypeAdapter<Task> {
  @override
  final int typeId = 0;

  @override
  Task read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return Task(
      task: fields[0] as String,
      done: fields[1] == null ? false : fields[1] as bool,
      description: fields[2] == null ? '' : fields[2] as String,
      dueDate: fields[3] as DateTime?,
      priority: fields[4] == null ? 'Medium' : fields[4] as String,
      status: fields[5] == null ? 'Not Started' : fields[5] as String,
      category: fields[6] == null ? 'Personal' : fields[6] as String,
      delegatedTo: fields[7] as String?,
      repeatTask: fields[8] == null ? false : fields[8] as bool,
      repeatFrequency: fields[9] as String?,
      urgent: fields[10] == null ? false : fields[10] as bool,
      important: fields[11] == null ? false : fields[11] as bool,
      estimatedMinutes: fields[12] == null ? 0 : fields[12] as int,
      hourSlot: fields[13] as int?,
      colorValue: fields[14] == null ? 4280191205 : fields[14] as int,
      routineEnabled: fields[15] == null ? true : fields[15] as bool,
      id: fields[16] as String?,
      steps: (fields[17] as List?)?.map((step) {
        // Schema 3 wrote registered objects. Schema 4 uses Hive primitives
        // so an older TaskAdapter can read past this field.
        if (step is TaskStep) return step;
        return TaskStep.fromMap((step as Map).cast<String, dynamic>());
      }).toList(),
      legacyCloudId: fields[18] as String?,
      recurringSeriesId: fields[19] as String?,
      magicEstimate: TaskEstimate.fromMap(fields[20]),
      preserveLegacySeries: true,
    );
  }

  @override
  void write(BinaryWriter writer, Task obj) {
    final fields = persistedFields(obj);
    writer.writeByte(fields.length);
    for (final entry in fields.entries) {
      writer
        ..writeByte(entry.key)
        ..write(entry.value);
    }
  }

  static Map<int, Object?> persistedFields(Task task) => {
        0: task.task,
        1: task.done,
        2: task.description,
        3: task.dueDate,
        4: task.priority,
        5: task.status,
        6: task.category,
        7: task.delegatedTo,
        8: task.repeatTask,
        9: task.repeatFrequency,
        10: task.urgent,
        11: task.important,
        12: task.estimatedMinutes,
        13: task.hourSlot,
        14: task.colorValue,
        15: task.routineEnabled,
        16: task.id,
        17: task.steps?.map((step) => step.toMap()).toList(),
        18: task.legacyCloudId,
        19: task.recurringSeriesId,
        20: task.magicEstimate?.toMap(),
      };

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TaskAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
