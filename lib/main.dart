import 'dart:async';
import 'dart:io' show File;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;

import 'firebase_options.dart';
import 'auth_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tasks',
      theme: ThemeData(
        primarySwatch: Colors.green,
        brightness: Brightness.light,
      ),
      debugShowCheckedModeBanner: false,
      home: StreamBuilder<User?>(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          if (snapshot.hasData) {
            return const TaskManagerScreen();
          } else {
            return const AuthScreen();
          }
        },
      ),
    );
  }
}

class TaskManagerScreen extends StatefulWidget {
  const TaskManagerScreen({super.key});

  @override
  _TaskManagerScreenState createState() => _TaskManagerScreenState();
}

class _TaskManagerScreenState extends State<TaskManagerScreen> {
  final _textController = TextEditingController();
  final _itemsCollection = FirebaseFirestore.instance.collection('tarefas');
  final ImagePicker _picker = ImagePicker();

  int _selectedPriority = 2;
  int? _filterPriority;
  bool _orderByTimestampDescending = false;
  XFile? _selectedImage;
  bool _isUploading = false;
  double _uploadProgress = 0.0;

  User? get _currentUser => FirebaseAuth.instance.currentUser;

  Future<void> _pickImage() async {
    try {
      final pickedFile = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1200,
        maxHeight: 1200,
        imageQuality: 85,
      );
      if (pickedFile != null) {
        setState(() {
          _selectedImage = pickedFile;
          _uploadProgress = 0.0;
        });
        print('Imagem selecionada: ${pickedFile.path}');

        final fileSize = await pickedFile.length();
        print('Tamanho do arquivo: ${fileSize} bytes');
        
        if (fileSize > 5 * 1024 * 1024) { 
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Imagem muito grande. Escolha uma imagem menor que 5MB.')),
          );
          setState(() {
            _selectedImage = null;
          });
          return;
        }
      }
    } catch (e) {
      print('Erro ao selecionar imagem: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao selecionar imagem: $e')),
      );
    }
  }

  Future<Uint8List> _getImageBytes(XFile imageFile) async {
    try {
      if (kIsWeb) {
        if (imageFile.path.startsWith('blob:')) {
          print('Convertendo blob URL para bytes...');
          final response = await http.get(Uri.parse(imageFile.path));
          if (response.statusCode == 200) {
            print('Conversão bem-sucedida: ${response.bodyBytes.length} bytes');
            return response.bodyBytes;
          } else {
            throw Exception('Falha ao carregar blob: ${response.statusCode}');
          }
        }
      }
      // Para mobile ou outros casos
      final bytes = await imageFile.readAsBytes();
      print('Bytes lidos do arquivo: ${bytes.length} bytes');
      return bytes;
    } catch (e) {
      print('Erro ao obter bytes da imagem: $e');
      rethrow;
    }
  }

  Future<String?> _uploadImage(XFile imageFile) async {
    try {
      print('=== INICIANDO UPLOAD ===');
      print('Usuário: ${_currentUser!.uid}');

      final imageData = await _getImageBytes(imageFile);
      print('Tamanho da imagem: ${imageData.length} bytes');

      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final fileName = '${timestamp}_${imageFile.name}';
      
      final ref = FirebaseStorage.instance
          .ref()
          .child('tarefas')
          .child(_currentUser!.uid)
          .child(fileName);

      print('📁 Caminho no Storage: tarefas/${_currentUser!.uid}/$fileName');

      final metadata = SettableMetadata(
        contentType: 'image/jpeg',
        customMetadata: {
          'uploadedBy': _currentUser!.uid,
          'uploadedAt': DateTime.now().toIso8601String(),
        },
      );

      print('Iniciando upload direto...');
      
      final uploadTask = ref.putData(imageData, metadata);
  
      uploadTask.snapshotEvents.listen((taskSnapshot) {
        final progress = (taskSnapshot.bytesTransferred / taskSnapshot.totalBytes);
        setState(() {
          _uploadProgress = progress;
        });
        print('Progresso: ${(progress * 100).toStringAsFixed(1)}%');
      });

      print('Aguardando conclusão do upload...');
      final taskSnapshot = await uploadTask.whenComplete(() {
        print('Upload completo!');
      });

      print('Bytes transferidos: ${taskSnapshot.bytesTransferred}');

      final downloadUrl = await ref.getDownloadURL();
      print('URL obtida: $downloadUrl');
      
      setState(() {
        _uploadProgress = 1.0;
      });
      
      return downloadUrl;

    } catch (e) {
      print('ERRO NO UPLOAD: $e');
      print('Tipo do erro: ${e.runtimeType}');
      
      setState(() {
        _uploadProgress = 0.0;
      });

      if (e.toString().contains('retry-limit-exceeded')) {
        throw Exception('Tempo limite excedido. Verifique sua conexão com a internet.');
      } else if (e.toString().contains('permission-denied')) {
        throw Exception('Permissão negada. Verifique as regras do Firebase Storage.');
      } else if (e.toString().contains('unauthenticated')) {
        throw Exception('Usuário não autenticado. Faça login novamente.');
      } else {
        throw Exception('Falha no upload: ${e.toString()}');
      }
    }
  }

  Future<void> _addItem() async {
    if (_textController.text.isEmpty || _currentUser == null) return;

    if (_isUploading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('⏳ Aguarde o upload da imagem...')),
      );
      return;
    }

    try {
      String? imageUrl;

      if (_selectedImage != null) {
        setState(() {
          _isUploading = true;
          _uploadProgress = 0.0;
        });

        print('=== PROCESSANDO IMAGEM ===');
        imageUrl = await _uploadImage(_selectedImage!);
        print('=== IMAGEM PROCESSADA ===');
      }

      print('Salvando tarefa no Firestore...');
      await _itemsCollection.add({
        'title': _textController.text.trim(),
        'isDone': false,
        'priority': _selectedPriority,
        'timestamp': Timestamp.now(),
        'userId': _currentUser!.uid,
        'ownerEmail': _currentUser!.email,
        'imageUrl': imageUrl,
        'sharedWith': [],
      });
      print('🎉 Tarefa salva com sucesso!');

      _textController.clear();
      setState(() {
        _selectedPriority = 2;
        _selectedImage = null;
        _isUploading = false;
        _uploadProgress = 0.0;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tarefa adicionada com sucesso!')),
      );

    } catch (e) {
      print('Erro ao adicionar tarefa: $e');
      setState(() {
        _isUploading = false;
        _uploadProgress = 0.0;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro: ${e.toString()}')),
      );
    }
  }

  // ... (mantenha os outros métodos: _toggleDone, _deleteItem, _editItem, _shareTask, etc.)

  @override
  Widget build(BuildContext context) {
    if (_currentUser == null) {
      return const Scaffold(body: Center(child: Text('Usuário não autenticado')));
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Minhas Tarefas'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: () async => await FirebaseAuth.instance.signOut(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: DropdownButtonFormField<int?>(
                  value: _filterPriority,
                  decoration: const InputDecoration(
                    labelText: 'Filtrar por prioridade',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('Todas')),
                    DropdownMenuItem(value: 1, child: Text('Baixa')),
                    DropdownMenuItem(value: 2, child: Text('Média')),
                    DropdownMenuItem(value: 3, child: Text('Alta')),
                  ],
                  onChanged: (v) => setState(() {
                    _filterPriority = v;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                onPressed: () => setState(() {
                  _orderByTimestampDescending = !_orderByTimestampDescending;
                }),
                icon: Icon(_orderByTimestampDescending ? Icons.arrow_downward : Icons.arrow_upward),
                label: const Text('Ordenar'),
              ),
            ]),
          ),
          Expanded(
            child: StreamBuilder<List<QueryDocumentSnapshot>>(
              stream: _combinedTasksStream(),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(child: Text('❌ Erro: ${snapshot.error}'));
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final docs = snapshot.data!;
                if (docs.isEmpty) {
                  return const Center(child: Text('📭 Nenhuma tarefa encontrada'));
                }
                return ListView.builder(
                  itemCount: docs.length,
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final data = doc.data()! as Map<String, dynamic>;
                    final title = data['title'] as String? ?? '';
                    final isDone = data['isDone'] as bool? ?? false;
                    final priority = data['priority'] as int? ?? 2;
                    final imageUrl = data['imageUrl'] as String?;
                    final sharedWith = data['sharedWith'] as List<dynamic>? ?? [];

                    return Card(
                      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _getPriorityIcon(priority),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    title,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      decoration: isDone ? TextDecoration.lineThrough : null,
                                      color: isDone ? Colors.grey : null,
                                    ),
                                  ),
                                ),
                                Wrap(
                                  spacing: 4,
                                  children: [
                                    IconButton(
                                      icon: Icon(isDone ? Icons.check_box : Icons.check_box_outline_blank, size: 20),
                                      onPressed: () => _toggleDone(doc.id, isDone),
                                      tooltip: isDone ? 'Marcar como pendente' : 'Marcar como concluído',
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.edit, size: 20),
                                      onPressed: () => _showEditDialog(doc.id, title, priority),
                                      tooltip: 'Editar',
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.share, size: 20),
                                      onPressed: () => _shareTask(doc.id, sharedWith),
                                      tooltip: 'Compartilhar',
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete, size: 20),
                                      onPressed: () => _deleteItem(doc.id),
                                      tooltip: 'Excluir',
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            if (imageUrl != null && imageUrl.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Container(
                                height: 150,
                                width: double.infinity,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: Colors.grey[100],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.network(
                                    imageUrl,
                                    fit: BoxFit.cover,
                                    loadingBuilder: (context, child, loadingProgress) {
                                      if (loadingProgress == null) return child;
                                      return Center(
                                        child: CircularProgressIndicator(
                                          value: loadingProgress.expectedTotalBytes != null
                                              ? loadingProgress.cumulativeBytesLoaded /
                                                  loadingProgress.expectedTotalBytes!
                                              : null,
                                        ),
                                      );
                                    },
                                    errorBuilder: (context, error, stackTrace) {
                                      return Container(
                                        color: Colors.grey[200],
                                        child: const Column(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          children: [
                                            Icon(Icons.error_outline, color: Colors.grey, size: 40),
                                            SizedBox(height: 4),
                                            Text(
                                              'Erro ao carregar imagem',
                                              style: TextStyle(color: Colors.grey, fontSize: 12),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ],
                            if (sharedWith.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  const Icon(Icons.people, size: 14, color: Colors.green),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Compartilhada com ${sharedWith.length} pessoa(s)',
                                    style: const TextStyle(fontSize: 12, color: Colors.green),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                TextField(
                  controller: _textController,
                  decoration: const InputDecoration(
                    labelText: 'Nova tarefa',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    DropdownButton<int>(
                      value: _selectedPriority,
                      items: const [
                        DropdownMenuItem(value: 1, child: Text('Baixa')),
                        DropdownMenuItem(value: 2, child: Text('Média')),
                        DropdownMenuItem(value: 3, child: Text('Alta')),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setState(() {
                            _selectedPriority = v;
                          });
                        }
                      },
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: _isUploading ? null : _pickImage,
                      icon: const Icon(Icons.image),
                      label: const Text('Selecionar imagem'),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _isUploading ? null : _addItem,
                        icon: _isUploading 
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.add),
                        label: _isUploading ? const Text('Enviando...') : const Text('Adicionar tarefa'),
                      ),
                    ),
                  ],
                ),
                if (_selectedImage != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    height: 100,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: Colors.grey[100],
                    ),
                    child: kIsWeb
                        ? Image.network(_selectedImage!.path, fit: BoxFit.cover)
                        : Image.file(File(_selectedImage!.path), fit: BoxFit.cover),
                  ),
                  TextButton(
                    onPressed: _isUploading ? null : () => setState(() {
                      _selectedImage = null;
                      _uploadProgress = 0.0;
                    }),
                    child: const Text('Remover imagem'),
                  ),
                ],
                if (_isUploading) ...[
                  const SizedBox(height: 8),
                  Column(
                    children: [
                      LinearProgressIndicator(value: _uploadProgress),
                      const SizedBox(height: 4),
                      Text(
                        'Fazendo upload da imagem... ${(_uploadProgress * 100).toStringAsFixed(0)}%',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleDone(String docId, bool isDone) async {
    await _itemsCollection.doc(docId).update({'isDone': !isDone});
  }

  Future<void> _deleteItem(String docId) async {
    await _itemsCollection.doc(docId).delete();
  }

  Future<void> _editItem(String docId, String newTitle, int newPriority) async {
    await _itemsCollection.doc(docId).update({
      'title': newTitle,
      'priority': newPriority,
    });
  }

  void _shareTask(String docId, List<dynamic> currentSharedWith) {
    final TextEditingController emailController = TextEditingController();

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Compartilhar tarefa'),
          content: TextField(
            controller: emailController,
            decoration: const InputDecoration(
              labelText: 'E-mail do usuário',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              child: const Text('Cancelar'),
              onPressed: () => Navigator.pop(context),
            ),
            TextButton(
              child: const Text('Compartilhar'),
              onPressed: () async {
                final email = emailController.text.trim();
                if (email.isNotEmpty) {
                  final updatedList = List<String>.from(currentSharedWith);
                  if (!updatedList.contains(email)) {
                    updatedList.add(email);
                    await _itemsCollection.doc(docId).update({
                      'sharedWith': updatedList,
                    });
                  }
                }
                Navigator.pop(context);
              },
            ),
          ],
        );
      },
    );
  }

  void _showEditDialog(String docId, String currentTitle, int currentPriority) {
    final controller = TextEditingController(text: currentTitle);
    int editPriority = currentPriority;

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Editar Tarefa'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: controller, decoration: const InputDecoration(hintText: "Novo título")),
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              value: editPriority,
              decoration: const InputDecoration(labelText: 'Prioridade', border: OutlineInputBorder()),
              items: const [
                DropdownMenuItem(value: 1, child: Text('Baixa')),
                DropdownMenuItem(value: 2, child: Text('Média')),
                DropdownMenuItem(value: 3, child: Text('Alta')),
              ],
              onChanged: (v) => editPriority = v ?? editPriority,
            ),
          ],
        ),
        actions: [
          TextButton(
            child: const Text('Salvar'),
            onPressed: () {
              if (controller.text.trim().isNotEmpty) {
                _editItem(docId, controller.text.trim(), editPriority);
                Navigator.pop(context);
              }
            },
          ),
          TextButton(child: const Text('Cancelar'), onPressed: () => Navigator.pop(context)),
        ],
      ),
    );
  }

  Icon _getPriorityIcon(int p) {
    switch (p) {
      case 3:
        return const Icon(Icons.flag, color: Color(0xFF251A85));
      case 2:
        return const Icon(Icons.flag, color: Color(0xFF2B2EC5));
      case 1:
        return const Icon(Icons.flag, color: Color(0xFF8EA8E0));
      default:
        return const Icon(Icons.flag, color: Colors.grey);
    }
  }

  Stream<List<QueryDocumentSnapshot>> _combinedTasksStream() {
    final uid = _currentUser!.uid;
    final email = _currentUser!.email;

    final ownStream = _itemsCollection.where('userId', isEqualTo: uid).snapshots();
    final sharedStream = _itemsCollection.where('sharedWith', arrayContains: email).snapshots();

    final controller = StreamController<List<QueryDocumentSnapshot>>();
    List<QueryDocumentSnapshot> ownDocs = [];
    List<QueryDocumentSnapshot> sharedDocs = [];

    late StreamSubscription sub1;
    late StreamSubscription sub2;

    void emitCombined() {
      final map = <String, QueryDocumentSnapshot>{};
      for (var d in ownDocs) map[d.id] = d;
      for (var d in sharedDocs) map[d.id] = d;
      var list = map.values.toList();

      if (_filterPriority != null) {
        list = list.where((doc) {
          final p = (doc.data() as Map<String, dynamic>)['priority'] as int?;
          return p == _filterPriority;
        }).toList();
      }

      list.sort((a, b) {
        final ta = (a.data() as Map)['timestamp'] as Timestamp?;
        final tb = (b.data() as Map)['timestamp'] as Timestamp?;
        final da = ta?.toDate() ?? DateTime.fromMillisecondsSinceEpoch(0);
        final db = tb?.toDate() ?? DateTime.fromMillisecondsSinceEpoch(0);
        return _orderByTimestampDescending ? db.compareTo(da) : da.compareTo(db);
      });

      controller.add(list);
    }

    sub1 = ownStream.listen((snap) {
      ownDocs = snap.docs;
      emitCombined();
    });
    sub2 = sharedStream.listen((snap) {
      sharedDocs = snap.docs;
      emitCombined();
    });

    controller.onCancel = () {
      sub1.cancel();
      sub2.cancel();
    };

    return controller.stream;
  }
}