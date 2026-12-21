import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';

// 分类选择器对话框
class CategorySelectorDialog extends StatefulWidget {
  final List<String> categories;
  final List<String> initialSelectedCategories;
  final Function(List<String>) onCategoriesSelected;

  const CategorySelectorDialog({
    Key? key,
    required this.categories,
    required this.initialSelectedCategories,
    required this.onCategoriesSelected,
  }) : super(key: key);

  @override
  State<CategorySelectorDialog> createState() => _CategorySelectorDialogState();
}

class _CategorySelectorDialogState extends State<CategorySelectorDialog> {
  late List<String> _selectedCategories;

  @override
  void initState() {
    super.initState();
    _selectedCategories = List.from(widget.initialSelectedCategories);
  }
  
  @override
  void dispose() {
    // 确保在组件销毁时清理资源
    super.dispose();
  }

  void _toggleCategory(String category) {
    setState(() {
      if (_selectedCategories.contains(category)) {
        _selectedCategories.remove(category);
      } else {
        _selectedCategories.add(category);
      }
    });
  }

  void _selectAll() {
    setState(() {
      _selectedCategories.clear();
      _selectedCategories.addAll(widget.categories);
    });
  }

  void _clearAll() {
    setState(() {
      _selectedCategories.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "选择分类 (${_selectedCategories.length}/${widget.categories.length})",
      content: SizedBox(
        //width: MediaQuery.of(context).size.width * 0.8,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 全选/取消全选按钮
            Row(
              children: [
                TextButton(
                  onPressed: _selectAll,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.primary,
                  ),
                  child: const Text("全选"),
                ),
                TextButton(
                  onPressed: _clearAll,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.primary,
                  ),
                  child: const Text("取消全选"),
                ),
              ],
            ),
            
            const SizedBox(height: 16),
            
            // 分类选择器
            SizedBox(
              height: MediaQuery.of(context).size.height * 0.6,
              child: SingleChildScrollView(
                child: Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: widget.categories.map<Widget>((category) {
                       final isSelected = _selectedCategories.contains(category);
                       return FilterChipFixedWidth(
                         label: Text(category, style: const TextStyle(fontSize: 15)),
                         selected: isSelected,
                         onSelected: (selected) => _toggleCategory(category),
                       );
                     }).toList(),
                  ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        Button.outlined(
          onPressed: () {
            Navigator.of(context).pop();
          },
          child: const Text("取消"),
        ),
        Button.filled(
          onPressed: () {
            widget.onCategoriesSelected(_selectedCategories);
            Navigator.of(context).pop();
          },
          child: const Text("确定"),
        ),
      ],
    );
  }
}
